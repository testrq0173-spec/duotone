import 'dart:async';

import 'package:flutter/material.dart';

import '../data/models.dart';
import '../data/words.dart';
import 'app.dart';
import 'common.dart';
import 'look.dart';
import 'shelf_page.dart';

class SearchPage extends StatefulWidget {
  const SearchPage({super.key});
  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  String _query = '';
  SearchKind _kind = SearchKind.songs;
  List<String> _suggested = const [];
  Timer? _wait;

  @override
  void dispose() {
    _wait?.cancel();
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _typed(String v) {
    _wait?.cancel();
    setState(() {
      _query = '';
      if (v.trim().isEmpty) _suggested = const [];
    });
    if (v.trim().isEmpty) return;
    _wait = Timer(const Duration(milliseconds: 250), () async {
      try {
        final found = await Services.of(context).api.suggestions(v);
        if (mounted && _text.text == v) setState(() => _suggested = found);
      } catch (_) {
        // Searching works without them.
      }
    });
  }

  Future<List<Shelf>> _find(Services s) async {
    final found = await s.api.search(_query, _kind);
    return [if (found.tracks.isNotEmpty || found.collections.isNotEmpty) found];
  }

  void _search(String q) {
    q = q.trim();
    if (q.isEmpty) return;
    _wait?.cancel();
    _text.text = q;
    _focus.unfocus();
    Services.of(context).library.searched(q);
    setState(() => _query = q);
  }

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    final g = Glass.of(context);
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 16, 8),
              child: Row(
                children: [
                  const BackButton(),
                  Expanded(
                    child: SearchBar(
                      autoFocus: true,
                      constraints: const BoxConstraints(minHeight: 46),
                      backgroundColor: WidgetStatePropertyAll(g.searchFill),
                      shape: WidgetStatePropertyAll(g.searchShape),
                      hintStyle: WidgetStatePropertyAll(TextStyle(fontSize: 14.5, color: g.dim)),
                      controller: _text,
                      focusNode: _focus,
                      hintText: tr(s.settings.podcasts ? 'nav-search-podcasts' : 'nav-search-music'),
                      elevation: const WidgetStatePropertyAll(0),
                      leading: Icon(Lucide.search, size: 18, color: g.dim),
                      textInputAction: TextInputAction.search,
                      onChanged: _typed,
                      onSubmitted: _search,
                      trailing: [
                        ListenableBuilder(
                          listenable: _text,
                          builder: (_, _) => _text.text.isEmpty
                              ? const SizedBox.shrink()
                              : IconButton(
                                  tooltip: tr('nav-clear-search'),
                                  icon: const Icon(Lucide.x),
                                  onPressed: () {
                                    _text.clear();
                                    _focus.requestFocus();
                                    _typed('');
                                  },
                                ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (_query.isNotEmpty)
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  spacing: 8,
                  children: [
                    for (final k in SearchKind.values)
                      if ((s.settings.podcasts || !const {SearchKind.podcasts, SearchKind.episodes}.contains(k)) &&
                          !(s.settings.hideVideos && k == SearchKind.videos))
                        GlassChip(label: k.label, selected: k == _kind, onTap: () => setState(() => _kind = k)),
                  ],
                ),
              ),
            Expanded(
              child: _query.isEmpty
                  ? ListenableBuilder(listenable: s.library, builder: (_, _) => _before(s))
                  : Loaded<Shelf>(
                      key: ValueKey((_query, _kind)),
                      known: () => s.api.known(() => _find(s)),
                      load: () => _find(s),
                      empty: tr('nav-no-results'),
                      builder: (_, found) => ListView(
                        children: [
                          for (final t in found.single.tracks) TrackTile(t, onTap: () => s.player.playWithRadio(t)),
                          for (final c in found.single.collections) CollectionTile(c),
                        ],
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _before(Services s) {
    if (_text.text.trim().isNotEmpty) {
      return ListView(
        children: [
          for (final q in _suggested)
            ListTile(
              leading: const Icon(Lucide.search),
              title: Text(q, maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () => _search(q),
            ),
        ],
      );
    }
    if (s.library.searches.isEmpty) {
      return Notice(icon: Lucide.search, text: tr('nav-search-music'));
    }
    return ListView(
      children: [
        for (final q in s.library.searches)
          ListTile(
            leading: const Icon(Lucide.history),
            title: Text(q, maxLines: 1, overflow: TextOverflow.ellipsis),
            trailing: IconButton(
              tooltip: '${tr('nav-remove-recent-search')}: $q',
              icon: const Icon(Lucide.x),
              onPressed: () => s.library.forgetSearch(q),
            ),
            onTap: () => _search(q),
          ),
      ],
    );
  }
}
