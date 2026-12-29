import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../data/downloads.dart';
import '../data/library.dart';
import '../data/lyrics.dart';
import '../data/music_api.dart';
import '../data/preset.dart';
import '../data/scrobble.dart';
import '../data/settings.dart';
import '../data/taste.dart';
import '../data/translate.dart';
import '../data/update.dart';
import '../data/words.dart';
import '../player/connect.dart';
import '../player/jam.dart';
import '../player/player.dart';
import 'backdrop.dart';
import 'common.dart';
import 'update_dialog.dart';
import 'explore_page.dart';
import 'home_page.dart';
import 'library_page.dart';
import 'look.dart';
import 'mini_player.dart';
import 'theme_icon.dart';
import 'transfer_page.dart';

class Services {
  const Services({
    required this.api,
    required this.library,
    required this.taste,
    required this.player,
    required this.lyrics,
    required this.settings,
    required this.downloads,
    required this.scrobbler,
    required this.spotify,
    required this.translator,
    required this.jam,
    required this.connect,
    required this.updater,
  });
  final MusicApi api;
  final Library library;
  final Taste taste;
  final Player player;
  final LyricsApi lyrics;
  final Settings settings;
  final Downloads downloads;
  final Scrobbler scrobbler;
  final SpotifyImport spotify;
  final Translator translator;
  final Jam jam;
  final Connect connect;
  final Updater updater;

  static Services of(BuildContext context) => context.getInheritedWidgetOfExactType<_Scope>()!.services;
  static Artwork artOf(BuildContext context) => context.getInheritedWidgetOfExactType<_Scope>()!.art;
}

class _Scope extends InheritedWidget {
  const _Scope({required this.services, required this.art, required super.child});
  final Services services;
  final Artwork art;
  @override
  bool updateShouldNotify(_Scope old) => false;
}

/// The accent picked, or the theme's, or the cover's.
Color chosenAccent(Settings s, Artwork art) =>
    s.accent == Accent.theme ? s.preset.accent ?? art.accent : Color(s.accent.color);

class DuotoneApp extends StatefulWidget {
  const DuotoneApp({super.key, required this.services});
  final Services services;
  @override
  State<DuotoneApp> createState() => _DuotoneAppState();
}

class _DuotoneAppState extends State<DuotoneApp> {
  late final _art = Artwork(widget.services.player);

  String _language = '';

  @override
  void initState() {
    super.initState();
    _language = widget.services.settings.language;
    widget.services.settings.addListener(_settings);
  }

  /// The words change where they are, with the page the listener is on.
  Future<void> _settings() async {
    final wanted = widget.services.settings.language;
    if (wanted == _language) return;
    _language = wanted;
    await useLanguage(wanted.isEmpty ? closestLanguage(WidgetsBinding.instance.platformDispatcher.locale) : wanted);
    if (!mounted) return;
    void again(Element e) {
      e.markNeedsBuild();
      e.visitChildren(again);
    }

    setState(() {});
    again(context as Element);
  }

  @override
  void dispose() {
    widget.services.settings.removeListener(_settings);
    _art.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.services.settings;
    return _Scope(
      services: widget.services,
      art: _art,
      child: ListenableBuilder(
        listenable: Listenable.merge([s, _art]),
        builder: (context, _) {
          final accent = chosenAccent(s, _art);
          ThemeData look({required bool light}) =>
              duotoneTheme(s.preset, accent, light: light, accentControls: s.accentControls);
          return MaterialApp(
            title: 'Duotone',
            theme: look(light: true),
            darkTheme: look(light: false),
            themeMode: switch (s.look) {
              Look.dark => ThemeMode.dark,
              Look.light => ThemeMode.light,
              Look.system => ThemeMode.system,
            },
            locale: appLocale,
            supportedLocales: [
              for (final l in languages.keys) Locale(l.split('-').first, l.split('-').elementAtOrNull(1)),
            ],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            debugShowCheckedModeBanner: false,
            // One backdrop behind every page: they're see-through.
            builder: (_, child) => Backdrop(art: _art, player: widget.services.player, settings: s, child: child),
            home: const Shell(),
          );
        },
      ),
    );
  }
}

/// The tabs, each with pages of its own, over the player bar.
class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

const _tabs = [
  (Lucide.house, 'settings-home', HomePage()),
  (Lucide.compass, 'nav-explore', ExplorePage()),
  (Lucide.library, 'nav-library', LibraryPage()),
];

class _ShellState extends State<Shell> {
  int _tab = 0;
  final _opened = {0};
  final _navigators = List.generate(_tabs.length, (_) => GlobalKey<NavigatorState>());

  @override
  void initState() {
    super.initState();
    final s = Services.of(context);
    currentTab = () => _navigators[_tab].currentState?.overlay?.context;
    void show(String m) {
      if (mounted) say(context, m);
    }

    s.player.messages.listen(show);
    s.downloads.messages.listen(show);
    s.jam.messages.listen(show);
    s.connect.messages.listen(show);
    s.connect.addListener(_letIn);
    s.updater.addListener(_newVersion);
    _life = AppLifecycleListener(
      onStateChange: (v) {
        s.connect.open = v == AppLifecycleState.resumed;
        if (v == AppLifecycleState.resumed) _lookForUpdate();
      },
    );
    // Once the first songs have loaded.
    _firstLook = Timer(const Duration(seconds: 8), _lookForUpdate);
    _awake = Listenable.merge([s.player, s.settings])..addListener(_keepAwake);
  }

  late final AppLifecycleListener _life;
  bool _asking = false;

  late final Timer _firstLook;
  String? _told;

  void _lookForUpdate() {
    final s = Services.of(context);
    if (s.settings.autoUpdate) unawaited(s.updater.checkNowAndThen());
  }

  /// Said once each time the app runs; Settings › About has it after that.
  void _newVersion() {
    final u = Services.of(context).updater;
    final r = u.release;
    if (u.state != UpdateState.found || r == null || _told == r.version || !mounted) return;
    _told = r.version;
    unawaited(showUpdate(context));
  }

  /// Another device asks to control this phone.
  Future<void> _letIn() async {
    final c = Services.of(context).connect;
    if (_asking || c.asking.isEmpty || !mounted) return;
    _asking = true;
    final it = c.asking.first;
    // Whose it is decides whether liked songs and playlists are kept the same.
    final mine = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('connect-ask-title', {'name': it.name})),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tr('connect-ask-body')),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                // Another one when it had to connect again.
                child: ListenableBuilder(
                  listenable: c,
                  builder: (_, _) =>
                      Center(child: Text(it.code, style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700))),
                ),
              ),
              Text(tr('connect-ask-code')),
              const SizedBox(height: 10),
              Text(tr('connect-ask-mine')),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('connect-deny'))),
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('connect-guest'))),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('connect-mine'))),
        ],
      ),
    );
    _asking = false;
    c.answer(yes: mine != null, sync: mine ?? false);
    if (c.asking.isNotEmpty) unawaited(_letIn());
  }

  late final Listenable _awake;
  bool _on = false;

  void _keepAwake() {
    final s = Services.of(context);
    final on = s.player.playing && !s.player.away && (s.settings.keepScreenOn || s.player.video != null);
    if (on == _on) return;
    _on = on;
    unawaited(WakelockPlus.toggle(enable: on).catchError((Object e) => debugPrint('screen: $e')));
  }

  @override
  void dispose() {
    _firstLook.cancel();
    _awake.removeListener(_keepAwake);
    _life.dispose();
    super.dispose();
  }

  void _select(int i) {
    if (i == _tab) {
      _navigators[i].currentState?.popUntil((r) => r.isFirst);
    } else {
      setState(() {
        _tab = i;
        _opened.add(i);
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (popped, _) async {
      if (popped) return;
      if (await _navigators[_tab].currentState?.maybePop() ?? false) return;
      if (_tab != 0) return setState(() => _tab = 0);
      // Out to the home screen; the music goes on.
      await SystemNavigator.pop();
    },
    child: Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          for (final (i, tab) in _tabs.indexed)
            // Each tab loads when it's first opened.
            _opened.contains(i)
                ? Navigator(
                    key: _navigators[i],
                    onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (_) => tab.$3),
                  )
                : const SizedBox.shrink(),
        ],
      ),
      bottomNavigationBar: _Bars(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const PlayerBar(),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Row(
                  children: [
                    for (final (i, tab) in _tabs.indexed)
                      Expanded(
                        child: _NavItem(
                          name: const ['home', 'explore', 'library'][i],
                          icon: tab.$1,
                          label: tr(tab.$2),
                          selected: i == _tab,
                          onTap: () => _select(i),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// What the player bar and the tabs are on: the theme's own color for bars, or a shade of
/// the page's.
class _Bars extends StatelessWidget {
  const _Bars({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final p = g.preset;
    final own = g.light ? null : p.barColor;
    // A bar that floats has its fill to itself, and the tabs stand on the page.
    final fill = p.floats ? 0.0 : p.barAlpha;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: own?.withValues(alpha: fill) ?? g.panel(fill),
        border: p.barEdge > 0 && !p.floats ? Border(top: BorderSide(color: g.glass(p.barEdge))) : null,
      ),
      child: child,
    );
  }
}

/// ytm-rs's sidebar entry: the open page sits on a pill of glass.
class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.name,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final String name;
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final g = Glass.of(context);
    final scheme = Theme.of(context).colorScheme;
    // As the theme marks the page that's open.
    final p = g.preset;
    final (fill, on) = switch (p.nav) {
      NavLook.pill => (
        g.light ? g.glass(p.navPicked.clamp(0.06, 0.15)) : (p.navColor ?? Colors.white).withValues(alpha: p.navPicked),
        !g.light && p.navPicked > 0.6 && (p.navColor ?? Colors.white).computeLuminance() > 0.5
            ? const Color(0xFF0C0A0E)
            : scheme.onSurface,
      ),
      NavLook.accent => (scheme.primary.withValues(alpha: 0.2), scheme.primary),
      NavLook.bar => (Colors.transparent, scheme.onSurface),
      NavLook.text => (Colors.transparent, scheme.primary),
      NavLook.inverse => (scheme.onSurface, g.light ? Colors.white : const Color(0xFF0C0A0E)),
    };
    final color = selected ? on : g.dim;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: selected ? fill : Colors.transparent,
        borderRadius: BorderRadius.circular(p.navRadius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: p.navLabelsBelow ? 7 : 11, horizontal: 4),
            child: Flex(
              direction: p.navLabelsBelow ? Axis.vertical : Axis.horizontal,
              mainAxisSize: p.navLabelsBelow ? MainAxisSize.min : MainAxisSize.max,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                // The Bar look marks the open page with a bar of the accent.
                if (p.nav == NavLook.bar && !p.navLabelsBelow)
                  Container(
                    width: 3,
                    height: 18,
                    margin: const EdgeInsetsDirectional.only(end: 7),
                    decoration: BoxDecoration(
                      color: selected ? scheme.primary : Colors.transparent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ThemeIcon(name, icon, size: 20, color: color),
                SizedBox(width: p.navLabelsBelow ? 0 : 8, height: p.navLabelsBelow ? 3 : 0),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: p.navLabelsBelow ? 12 : 14,
                      color: color,
                      fontWeight: g.weight(selected ? FontWeight.w600 : FontWeight.w500),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
