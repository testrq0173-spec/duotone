import 'dart:math';

import '../data/models.dart';

enum Repeat { off, all, one }

/// What plays, and in which order. No audio here, so it's tested on its own.
class PlayQueue {
  List<Track> _tracks = [];
  int _index = -1;

  /// The songs that joined by themselves, not by the listener's hand.
  final _auto = Set<Track>.identity();
  Repeat repeat = Repeat.off;

  List<Track> get tracks => List.unmodifiable(_tracks);
  int get index => _index;
  Track? get current => _index >= 0 && _index < _tracks.length ? _tracks[_index] : null;
  bool get isLast => _index >= _tracks.length - 1;

  void replace(List<Track> tracks, int start) {
    _tracks = [...tracks];
    _auto.clear();
    _index = tracks.isEmpty ? -1 : start.clamp(0, tracks.length - 1);
  }

  /// The place of the song after this one, or null at the end. [ended]: the song played
  /// to its end, so repeating one song repeats it; a press of Next goes on regardless.
  int? following({required bool ended}) {
    if (current == null) return null;
    if (ended && repeat == Repeat.one) return _index;
    if (!isLast) return _index + 1;
    return repeat == Repeat.all ? 0 : null;
  }

  void jumpTo(int i) {
    if (i >= 0 && i < _tracks.length) _index = i;
  }

  // Copies, so a song queued twice is two entries the queue's list can tell apart.
  void playNext(Track t) => _tracks.insert(_index + 1, t.copyWith());

  void addAll(Iterable<Track> more) => _tracks.addAll(more.map((t) => t.copyWith()));

  /// Songs not in the queue already, as a radio starts with ones that are.
  int addNew(Iterable<Track> more) {
    final have = _tracks.map((t) => t.id).toSet();
    final fresh = [
      for (final t in more)
        if (have.add(t.id)) t,
    ];
    _tracks.addAll(fresh);
    _auto.addAll(fresh);
    return fresh.length;
  }

  /// Whether songs that joined by themselves are still to come, past the next one.
  bool get hasAuto => _tracks.skip(_index + 2).any(_auto.contains);

  /// [more] in place of the songs that joined by themselves and are still to come. The
  /// next one stays, as it may be loaded already, and so does what the listener put there.
  void renew(List<Track> more) {
    if (_index < 0) return;
    final from = min(_index + 2, _tracks.length);
    final kept = _tracks.sublist(from).where((t) => !_auto.contains(t)).toList();
    _tracks.replaceRange(from, _tracks.length, kept);
    addNew(more);
  }

  /// Takes a song out. The one playing stays.
  void removeAt(int i) {
    if (i < 0 || i >= _tracks.length || i == _index) return;
    _tracks.removeAt(i);
    if (i < _index) _index--;
  }

  /// Moves a song to [to], its place once it's been taken out.
  void move(int from, int to) {
    if (from < 0 || from >= _tracks.length || to < 0 || to >= _tracks.length) return;
    final t = _tracks.removeAt(from);
    _auto.remove(t);
    _tracks.insert(to, t);
    if (from == _index) {
      _index = to;
    } else if (from < _index && to >= _index) {
      _index--;
    } else if (from > _index && to <= _index) {
      _index++;
    }
  }

  void shuffleUpcoming([Random? random]) {
    if (isLast) return;
    final rest = _tracks.sublist(_index + 1)..shuffle(random);
    _tracks.replaceRange(_index + 1, _tracks.length, rest);
  }
}
