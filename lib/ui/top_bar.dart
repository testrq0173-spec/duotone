import 'package:flutter/material.dart';

import '../data/words.dart';
import 'app.dart';
import 'cast_sheet.dart';
import 'jam_page.dart';
import 'look.dart';
import 'recognize_sheet.dart';
import 'search_page.dart';
import 'settings_page.dart';

/// Over each tab, as over ytm-rs's pages: the logo, the search field and settings.
class TopBar extends StatelessWidget {
  const TopBar({super.key});

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    void go(Widget page) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 4, 8),
      child: Row(
        children: [
          const Logo(),
          const SizedBox(width: 12),
          Expanded(
            child: Material(
              color: g.searchFill,
              shape: g.searchShape,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => go(const SearchPage()),
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(start: 14),
                  child: Row(
                    children: [
                      Icon(
                        Lucide.search,
                        size: 17,
                        color: g.preset.searchAccent ? Theme.of(context).colorScheme.primary : g.dim,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          tr('nav-search-music'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 14, color: g.dim),
                        ),
                      ),
                      // As ytm-rs has it: the song playing nearby.
                      IconButton(
                        tooltip: tr('recognize-song'),
                        visualDensity: VisualDensity.compact,
                        icon: Icon(Lucide.headphones, size: 17, color: g.dim),
                        onPressed: () => showRecognize(context),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          // The listener's other devices, once one is near: also with nothing playing here.
          ListenableBuilder(
            listenable: Listenable.merge([Services.of(context).connect, Services.of(context).player]),
            builder: (context, _) {
              final s = Services.of(context);
              if (s.connect.devices.isEmpty && !s.player.away) return const SizedBox.shrink();
              return IconButton(
                tooltip: tr('settings-output-device'),
                icon: Icon(
                  Lucide.cast,
                  size: 20,
                  color: s.player.away ? Theme.of(context).colorScheme.primary : g.dim,
                ),
                onPressed: () => showCast(context),
              );
            },
          ),
          IconButton(
            tooltip: tr('nav-listen-together'),
            icon: ListenableBuilder(
              listenable: Services.of(context).jam,
              builder: (context, _) => Icon(
                Lucide.users,
                size: 20,
                color: Services.of(context).jam.active ? Theme.of(context).colorScheme.primary : g.dim,
              ),
            ),
            onPressed: () => go(const JamPage()),
          ),
          IconButton(
            tooltip: tr('settings-title'),
            icon: Icon(Lucide.settings, size: 20, color: g.dim),
            onPressed: () => go(const SettingsPage()),
          ),
        ],
      ),
    );
  }
}

/// The app's icon.
class Logo extends StatelessWidget {
  const Logo({super.key});

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/icon.png',
    width: 34,
    height: 34,
    filterQuality: FilterQuality.medium,
    semanticLabel: 'Duotone',
  );
}
