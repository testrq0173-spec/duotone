import 'words.dart';

/// One playable song.
class Track {
  const Track({
    required this.id,
    required this.title,
    required this.artist,
    this.album,
    this.artUrl,
    this.duration,
    this.explicit = false,
    this.artistId,
    this.albumId,
    this.plays,
    this.video = false,
    this.episode = false,
  });

  final String id;
  final String title;
  final String artist;
  final String? album;
  final String? artUrl;
  final Duration? duration;
  final bool explicit;

  /// The pages of its first artist and its album, where they have one.
  final String? artistId;
  final String? albumId;

  /// "2.2B plays", where the page says so.
  final String? plays;

  /// A video to show, not a song, and a podcast's episode.
  final bool video;
  final bool episode;

  /// The cover at about [size] pixels. Google's image server takes the size in the URL.
  String? art(int size) => sizedArt(artUrl, size);

  Track copyWith({String? artist, String? album, String? artUrl, bool? video}) => Track(
    id: id,
    title: title,
    artist: artist ?? this.artist,
    album: album ?? this.album,
    artUrl: artUrl ?? this.artUrl,
    duration: duration,
    explicit: explicit,
    artistId: artistId,
    albumId: albumId,
    plays: plays,
    video: video ?? this.video,
    episode: episode,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'artist': artist,
    'album': album,
    'artUrl': artUrl,
    'ms': duration?.inMilliseconds,
    if (explicit) 'e': true,
    if (video) 'v': true,
    if (episode) 'p': true,
    'artistId': ?artistId,
    'albumId': ?albumId,
  };

  factory Track.fromJson(Map<String, dynamic> j) => Track(
    id: j['id'] as String,
    title: j['title'] as String,
    artist: j['artist'] as String,
    album: j['album'] as String?,
    artUrl: j['artUrl'] as String?,
    duration: j['ms'] == null ? null : Duration(milliseconds: j['ms'] as int),
    explicit: j['e'] == true,
    video: j['v'] == true,
    episode: j['p'] == true,
    artistId: j['artistId'] as String?,
    albumId: j['albumId'] as String?,
  );

  @override
  bool operator ==(Object other) => other is Track && other.id == id;
  @override
  int get hashCode => id.hashCode;
}

enum Kind { album, playlist, artist, podcast }

/// An album, playlist or artist, opened by its browse id.
class Collection {
  const Collection({required this.browseId, required this.title, required this.subtitle, this.artUrl});

  final String browseId;
  final String title;
  final String subtitle;
  final String? artUrl;

  Kind get kind => browseId.startsWith('MPRE')
      ? Kind.album
      : browseId.startsWith('UC') || browseId.startsWith('MPLA')
      ? Kind.artist
      : browseId.startsWith('MPSP')
      ? Kind.podcast
      : Kind.playlist;
  bool get isAlbum => kind == Kind.album;
  String? art(int size) => sizedArt(artUrl, size);

  Map<String, dynamic> toJson() => {'id': browseId, 'title': title, 'subtitle': subtitle, 'artUrl': artUrl};
  factory Collection.fromJson(Map<String, dynamic> j) => Collection(
    browseId: j['id'] as String,
    title: j['title'] as String,
    subtitle: j['subtitle'] as String,
    artUrl: j['artUrl'] as String?,
  );

  @override
  bool operator ==(Object other) => other is Collection && other.browseId == browseId;
  @override
  int get hashCode => browseId.hashCode;
}

/// What a list's own page adds to the card that led there.
class CollectionInfo {
  const CollectionInfo({this.title = '', this.kind = '', this.by = '', this.byId, this.about = '', this.artUrl});
  final String title;

  /// "Album • 2024".
  final String kind;
  final String by;
  final String? byId;
  final String about;
  final String? artUrl;
}

/// A titled row on the home page: songs, or albums and playlists.
class Shelf {
  const Shelf({required this.title, this.tracks = const [], this.collections = const [], this.more, this.strap});

  final String title;

  /// The small line over the title.
  final String? strap;
  final List<Track> tracks;
  final List<Collection> collections;

  /// The whole list this row starts, where the page links to one.
  final PageLink? more;

  Map<String, dynamic> toJson() => {
    'title': title,
    'strap': strap,
    'tracks': tracks,
    'collections': collections,
    if (more case final m?) 'more': [m.browseId, m.params],
  };
  factory Shelf.fromJson(Map<String, dynamic> j) => Shelf(
    title: j['title'] as String,
    strap: j['strap'] as String?,
    tracks: [for (final t in j['tracks'] as List) Track.fromJson(t as Map<String, dynamic>)],
    collections: [for (final c in j['collections'] as List) Collection.fromJson(c as Map<String, dynamic>)],
    more: switch (j['more']) {
      [final String id, final String? params] => PageLink(id, params),
      _ => null,
    },
  );
}

/// The home page: its moods to pick from, and its rows.
class HomeFeed {
  const HomeFeed(this.chips, this.shelves);
  final List<HomeChip> chips;
  final List<Shelf> shelves;

  Map<String, dynamic> toJson() => {
    'chips': [
      for (final c in chips) [c.title, c.params, c.podcasts],
    ],
    'shelves': shelves,
  };
  factory HomeFeed.fromJson(Map<String, dynamic> j) => HomeFeed(
    [for (final c in j['chips'] as List) HomeChip(c[0] as String, c[1] as String, podcasts: c[2] as bool)],
    [for (final s in j['shelves'] as List) Shelf.fromJson(s as Map<String, dynamic>)],
  );
}

class HomeChip {
  const HomeChip(this.title, this.params, {this.podcasts = false});
  final String title;
  final String params;
  final bool podcasts;
}

/// A page by its browse id, with the parameters some need.
class PageLink {
  const PageLink(this.browseId, [this.params]);
  final String browseId;
  final String? params;
}

class ArtistPage {
  const ArtistPage({required this.name, this.artUrl, this.about, required this.shelves});
  final String name;
  final String? artUrl;
  final String? about;
  final List<Shelf> shelves;

  List<Track> get songs => shelves.expand((s) => s.tracks).toList();
}

/// A mood or genre, such as Chill, that opens a page of playlists.
class Mood {
  const Mood(this.title, this.params, this.color);
  final String title;
  final String params;
  final int color;
}

class MoodGroup {
  const MoodGroup(this.title, this.moods);
  final String title;
  final List<Mood> moods;
}

/// What a search looks for, with the parameter that asks for it.
enum SearchKind {
  songs('nav-songs', 'EgWKAQIIAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D'),
  videos('nav-videos', 'EgWKAQIQAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D'),
  albums('nav-albums', 'EgWKAQIYAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D'),
  artists('nav-artists', 'EgWKAQIgAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D'),
  playlists('nav-playlists', 'EgeKAQQoADgBahIQAxAEEAkQDhAKEAUQERAQEBU%3D'),
  community('nav-community-playlists', 'EgeKAQQoAEABahIQAxAEEAkQDhAKEAUQERAQEBU%3D'),
  podcasts('nav-podcasts', 'EgWKAQJQAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D'),
  episodes('nav-episodes', 'EgWKAQJIAWoQEAMQBBAJEAoQBRAREBAQFQ%3D%3D');

  const SearchKind(this.key, this.params);
  final String key;
  String get label => tr(key);
  final String params;
}

/// Where a song's audio is, and until when the address works.
class AudioStream {
  const AudioStream({
    required this.url,
    required this.userAgent,
    required this.hls,
    required this.expires,
    this.size,
    this.loudnessDb,
  });

  final Uri url;
  final String userAgent;

  /// An HLS playlist rather than one file.
  final bool hls;
  final DateTime expires;
  final int? size;

  /// How much louder than YouTube's target the song is, in dB.
  final double? loudnessDb;

  bool get usable => DateTime.now().isBefore(expires);
}

final _wh = RegExp(r'=w\d+-h\d+.*$');
final _s = RegExp(r'=s\d+.*$');

String? sizedArt(String? url, int size) {
  if (url == null) return null;
  if (_wh.hasMatch(url)) return url.replaceFirst(_wh, '=w$size-h$size-l90-rj');
  if (_s.hasMatch(url)) return url.replaceFirst(_s, '=s$size');
  return url;
}
