import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// Liked and recently played songs, playlists, saved albums and artists, and past
/// searches, kept on this phone.
class Library extends ChangeNotifier {
  Library(this._prefs)
    : _liked = _read(_prefs, 'liked', Track.fromJson),
      _recent = _read(_prefs, 'recent', Track.fromJson),
      _playlists = _read(_prefs, 'playlists', OwnPlaylist.fromJson),
      _saved = _read(_prefs, 'saved', Collection.fromJson),
      _searches = _prefs.getStringList('searches') ?? [];

  final SharedPreferences _prefs;
  final List<Track> _liked;
  final List<Track> _recent;
  final List<OwnPlaylist> _playlists;
  final List<Collection> _saved;
  final List<String> _searches;

  List<Track> get liked => List.unmodifiable(_liked);
  List<Track> get recent => List.unmodifiable(_recent);
  List<OwnPlaylist> get playlists => List.unmodifiable(_playlists);
  List<Collection> get saved => List.unmodifiable(_saved);
  List<String> get searches => List.unmodifiable(_searches);

  bool isLiked(Track t) => _liked.contains(t);

  void toggleLike(Track t) {
    if (!_liked.remove(t)) _liked.insert(0, t);
    _save('liked', _liked);
  }

  bool isSaved(Collection c) => _saved.contains(c);

  void toggleSaved(Collection c) {
    if (!_saved.remove(c)) _saved.insert(0, c);
    _prefs.setString('saved', jsonEncode([for (final c in _saved) c.toJson()]));
    notifyListeners();
  }

  OwnPlaylist newPlaylist(String name, [List<Track> tracks = const []]) {
    final p = OwnPlaylist(id: '${DateTime.now().microsecondsSinceEpoch}', name: name, tracks: [...tracks]);
    _playlists.insert(0, p);
    _savePlaylists();
    return p;
  }

  /// False if the song is in it already.
  bool addTo(OwnPlaylist p, Track t) {
    if (p.tracks.contains(t)) return false;
    p.tracks.add(t);
    _savePlaylists();
    return true;
  }

  void removeFrom(OwnPlaylist p, Track t) {
    p.tracks.remove(t);
    _savePlaylists();
  }

  void moveIn(OwnPlaylist p, int from, int to) {
    p.tracks.insert(to, p.tracks.removeAt(from));
    _savePlaylists();
  }

  void rename(OwnPlaylist p, String name) {
    p.name = name;
    _savePlaylists();
  }

  void deletePlaylist(OwnPlaylist p) {
    _playlists.remove(p);
    _savePlaylists();
  }

  void _savePlaylists() {
    _prefs.setString('playlists', jsonEncode([for (final p in _playlists) p.toJson()]));
    notifyListeners();
  }

  void played(Track t) {
    _recent
      ..remove(t)
      ..insert(0, t);
    if (_recent.length > 100) _recent.removeLast();
    _save('recent', _recent);
  }

  void searched(String q) {
    _searches
      ..remove(q)
      ..insert(0, q);
    if (_searches.length > 12) _searches.removeLast();
    _prefs.setStringList('searches', _searches);
    notifyListeners();
  }

  void forgetSearch(String q) {
    _searches.remove(q);
    _prefs.setStringList('searches', _searches);
    notifyListeners();
  }

  void _save(String key, List<Track> tracks) {
    _prefs.setString(key, jsonEncode([for (final t in tracks) t.toJson()]));
    notifyListeners();
  }

  static List<T> _read<T>(SharedPreferences p, String key, T Function(Map<String, dynamic>) parse) {
    try {
      return [for (final j in jsonDecode(p.getString(key) ?? '[]') as List) parse(j as Map<String, dynamic>)];
    } catch (e) {
      debugPrint('library: $key: $e');
      return [];
    }
  }
}
