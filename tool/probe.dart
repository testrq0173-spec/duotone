// Checks the real network path end to end. Run: dart run tool/probe.dart
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:music_mobile/data/models.dart';
import 'package:music_mobile/data/music_api.dart';
import 'package:music_mobile/data/sponsorblock.dart';

Future<void> main() async {
  final api = MusicApi();
  final sw = Stopwatch()..start();
  void say(String s) {
    stdout.writeln('${sw.elapsedMilliseconds}ms $s');
    sw.reset();
  }

  final songs = (await api.search('arijit singh kesariya', SearchKind.songs)).tracks;
  say('search: ${songs.length}');
  for (final t in songs.take(3)) {
    say('  ${t.id} | ${t.title} | ${t.artist} | ${t.album} | ${t.duration} | ${t.art(300)}');
  }
  for (final t in songs.take(3)) {
    final s = await api.stream(t.id);
    say('stream ${t.id}: hls=${s.hls} size=${s.size} until ${s.expires}');
    if (!s.hls) {
      final r = await http.get(s.url, headers: {'User-Agent': s.userAgent, 'Range': 'bytes=0-${s.size! - 1}'});
      say('  whole file: ${r.statusCode} ${r.bodyBytes.length} bytes');
    }
  }
  final radio = await api.radio(songs.first.id);
  say('radio: ${radio.length}, ${radio.skip(1).take(2).map((t) => '${t.title} / ${t.artist} / ${t.duration}')}');
  final feed = await api.home();
  final home = feed.shelves;
  final mood = await api.home(feed.chips.first.params);
  print('moods: ${feed.chips.map((c) => c.title).join(', ')}');
  print('${feed.chips.first.title}: ${mood.shelves.length} rows, first "${mood.shelves.first.title}"');
  print('own lyrics: ${(await api.lyrics('NJAv_7lHUIU'))?.length} characters');
  for (final s in home) {
    say('home: ${s.title}: ${s.tracks.length} songs, ${s.collections.length} lists');
  }
  final lists = [for (final s in home) ...s.collections];
  final picks = [lists.where((c) => c.isAlbum).firstOrNull, lists.where((c) => !c.isAlbum).firstOrNull];
  for (final c in picks.nonNulls) {
    final t = await api.collection(c);
    say(
      '${c.isAlbum ? 'album' : 'playlist'} "${c.title}" (${c.subtitle}): ${t.length}, first ${t.firstOrNull?.toJson()}',
    );
  }
  String show(Shelf s) =>
      '${s.title}: ${s.tracks.length} songs, ${s.collections.length} lists, more ${s.more?.browseId} '
      '${s.collections.firstOrNull?.title} (${s.collections.firstOrNull?.subtitle})';
  for (final k in SearchKind.values) {
    say('search ${show(await api.search('arijit singh', k))}');
  }
  say('suggestions: ${await api.suggestions('arij')}');
  final artist = (await api.search('arijit singh', SearchKind.artists)).collections.first;
  final a = await api.artist(artist.browseId);
  say('artist ${a.name}, art ${a.artUrl != null}, about ${a.about?.length}');
  for (final s in a.shelves) {
    say('  ${show(s)}');
  }
  final more = a.shelves.where((s) => s.more != null && !s.more!.browseId.startsWith('VL')).firstOrNull;
  if (more != null) say('  all: ${(await api.page(more.more!)).map(show)}');
  say('new: ${(await api.newReleases()).map(show)}');
  say('charts: ${(await api.charts()).map(show)}');
  final moods = await api.moods();
  say('moods: ${moods.map((g) => '${g.title} ${g.moods.length}')}');
  say(
    'mood: ${(await api.page(PageLink('FEmusic_moods_and_genres_category', moods.first.moods.first.params))).map(show)}',
  );
  say('loudness ${(await api.stream(songs.first.id)).loudnessDb}');
  api.saveData = true;
  say('small: ${(await api.stream(songs.first.id)).size}');
  say('sponsorblock: ${(await SponsorBlock().of('9bZkp7q19f0')).map((s) => '${s.start}-${s.end}')}');
  api.close();
  exit(0);
}
