import 'dart:async';

import 'package:flutter/material.dart';

import '../data/words.dart';
import '../player/cast.dart';
import '../player/connect.dart';
import 'app.dart';
import 'look.dart';

/// Where the music plays: this phone, or a Cast speaker or TV found on the Wi-Fi.
void showCast(BuildContext context) =>
    showModalBottomSheet<void>(context: context, isScrollControlled: true, builder: (_) => const _Cast());

class _Cast extends StatefulWidget {
  const _Cast();
  @override
  State<_Cast> createState() => _CastState();
}

class _CastState extends State<_Cast> {
  final _found = <CastDevice>{};
  StreamSubscription<CastDevice>? _search;
  bool _searching = true;
  CastDevice? _connecting;

  @override
  void initState() {
    super.initState();
    _look();
  }

  void _look() {
    setState(() => _searching = true);
    unawaited(_search?.cancel());
    _search = findCastDevices().listen(
      (d) => setState(() => _found.add(d)),
      onError: (Object e) => debugPrint('cast: $e'),
      onDone: () => mounted ? setState(() => _searching = false) : null,
    );
  }

  @override
  void dispose() {
    unawaited(_search?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    final (player, connect) = (s.player, s.connect);
    return ListenableBuilder(
      listenable: Listenable.merge([player, connect]),
      builder: (context, _) {
        final now = player.castingTo;
        Widget line(IconData icon, String name, bool on, VoidCallback act, {Widget? end, String? about}) => ListTile(
          leading: Icon(icon),
          title: Text(name),
          subtitle: about == null ? null : Text(about, maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: end ?? (on ? Icon(Lucide.check, color: Theme.of(context).colorScheme.primary) : null),
          onTap: act,
        );
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ListTile(
                  title: Text(tr('settings-output-device'), style: const TextStyle(fontWeight: FontWeight.w700)),
                  trailing: _searching
                      ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : IconButton(
                          tooltip: tr('nav-refresh'),
                          icon: const Icon(Icons.refresh_rounded),
                          onPressed: _look,
                        ),
                ),
                line(Icons.phone_android_rounded, tr('own-this-phone'), now == null && connect.target == null, () {
                  unawaited(player.away ? connect.here() : player.stopCasting());
                }),
                if (s.settings.connect) ...[
                  _heading(context, tr('connect-devices')),
                  for (final d in connect.devices)
                    line(
                      d.phone ? Icons.smartphone_rounded : Icons.computer_rounded,
                      d.name,
                      d == connect.target,
                      () => unawaited(connect.pick(d)),
                      about: connect.waiting != d.id
                          ? _playing(d)
                          : d.code.isEmpty
                          ? tr('connect-allow-there', {'name': d.name})
                          : tr('connect-code', {'name': d.name, 'code': d.code}),
                      end: connect.waiting == d.id
                          ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                          : null,
                    ),
                  if (connect.devices.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Text(tr('connect-none'), style: TextStyle(color: Glass.of(context).dim)),
                    ),
                  if (player.away) _volume(player.awayVolume, (v) => player.awayVolume = v),
                  _heading(context, tr('settings-on-your-network')),
                ],
                for (final d in {?now, ..._found})
                  line(
                    Lucide.cast,
                    d.name,
                    d == now,
                    () async {
                      if (d == now || _connecting != null) return;
                      setState(() => _connecting = d);
                      if (player.away) await connect.here();
                      await player.castTo(d);
                      if (mounted) setState(() => _connecting = null);
                    },
                    end: d == _connecting
                        ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : null,
                  ),
                if (!_searching && _found.isEmpty && now == null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                    child: Text(tr('own-no-speakers'), style: TextStyle(color: Glass.of(context).dim)),
                  ),
                if (now != null) _volume(player.castVolume, (v) => player.castVolume = v),
              ],
            ),
          ),
        );
      },
    );
  }

  static String? _playing(PeerDevice d) => d.playing ? d.track?.title : null;

  static Widget _heading(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    child: Text(
      text,
      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Glass.of(context).dim),
    ),
  );

  static Widget _volume(double at, ValueChanged<double> set) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
    child: Row(
      children: [
        const Icon(Icons.volume_up_outlined),
        Expanded(child: Slider(value: at.clamp(0, 1).toDouble(), onChanged: set)),
      ],
    ),
  );
}
