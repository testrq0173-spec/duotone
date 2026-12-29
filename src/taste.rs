//! What the listener likes, from what they play through, skip and like. It stays on this
//! computer (`taste.json`). The phone's app has the same in `lib/data/taste.dart`.
//!
//! A [`View`] of it orders what YouTube Music suggests: the songs that join the queue, and
//! a signed-out Home.

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};

use serde::{Deserialize, Serialize};

use crate::model::{Card, Shelf, ShelfKind, Target, Track};

const FILE: &str = "taste.json";
const MOST: usize = 600;
const DAY: f64 = 86_400.0;

/// How a song went with the listener so far.
#[derive(Clone, Debug, Serialize, Deserialize)]
struct Heard {
    track: Track,
    /// The last time, in Unix seconds.
    at: u64,
    plays: f64,
    skips: f64,
}

pub struct Taste {
    songs: HashMap<String, Heard>,
    file: PathBuf,
    /// Goes up with everything learnt.
    pub version: u64,
}

impl Taste {
    /// `recent`: what was played lately, all there is to go by from before this was kept.
    pub fn load(dir: &Path, recent: &[Track]) -> Self {
        let file = dir.join(FILE);
        let songs: Vec<Heard> = match std::fs::read(&file) {
            Ok(b) => serde_json::from_slice(&b).unwrap_or_else(|e| {
                log::warn!("taste: {e}");
                Vec::new()
            }),
            Err(_) => {
                let now = crate::unix_secs();
                recent.iter().enumerate().map(|(i, t)| Heard { track: t.clone(), at: now.saturating_sub(i as u64 * 3600), plays: 1.0, skips: 0.0 }).collect()
            }
        };
        Self { songs: songs.into_iter().map(|h| (h.track.id.clone(), h)).collect(), file, version: 0 }
    }

    /// `t` was heard up to `part` of its length. `skipped`: the listener went on to the next.
    pub fn heard(&mut self, t: &Track, part: f64, skipped: bool) {
        self.heard_at(t, part, skipped, crate::unix_secs());
        self.save();
    }

    fn heard_at(&mut self, t: &Track, part: f64, skipped: bool, now: u64) {
        let early = part < 0.35;
        if early && !skipped {
            return; // Something else was picked, which says little.
        }
        let h = self.songs.entry(t.id.clone()).or_insert_with(|| Heard { track: t.clone(), at: 0, plays: 0.0, skips: 0.0 });
        h.at = now;
        if early {
            h.skips += 1.0;
        } else {
            h.plays += if part > 0.7 { 1.0 } else { 0.5 };
            // Skipped before, but not this time.
            h.skips = (h.skips - 0.5).max(0.0);
        }
        if self.songs.len() > MOST
            && let Some(oldest) = self.songs.values().min_by_key(|h| h.at).map(|h| h.track.id.clone())
        {
            self.songs.remove(&oldest);
        }
        self.version += 1;
    }

    /// A song was liked or unliked.
    pub fn likes_changed(&mut self) {
        self.version += 1;
    }

    /// As it is now, with the `liked` songs, the latest first.
    pub fn view(&self, liked: Vec<Track>) -> View {
        View::new(self.songs.values().cloned().collect(), liked, crate::unix_secs())
    }

    /// Written whole, on a thread of its own; the last one started wins.
    fn save(&self) {
        static STARTED: AtomicU64 = AtomicU64::new(0);
        static WRITTEN: Mutex<u64> = Mutex::new(0);
        let n = STARTED.fetch_add(1, Ordering::Relaxed) + 1;
        let (songs, file) = (self.songs.values().cloned().collect::<Vec<_>>(), self.file.clone());
        std::thread::spawn(move || {
            let mut written = WRITTEN.lock().unwrap_or_else(|e| e.into_inner());
            if *written > n {
                return;
            }
            let part = file.with_extension("part");
            let done = serde_json::to_vec(&songs).map_err(std::io::Error::from).and_then(|b| std::fs::write(&part, b)).and_then(|()| std::fs::rename(&part, &file));
            match done {
                Ok(()) => *written = n,
                Err(e) => log::warn!("taste: saving: {e}"),
            }
        });
    }
}

/// The names in a song's or card's line of artists, in lower case.
fn names(line: &str) -> Vec<String> {
    line.to_lowercase().replace(" • ", ",").split([',', '&']).map(str::trim).filter(|n| !n.is_empty()).map(str::to_owned).collect()
}

fn first_artist(t: &Track) -> String {
    t.artists.first().map_or_else(|| t.id.clone(), |a| a.name.trim().to_lowercase())
}

/// The taste at one moment, to order lists by.
#[derive(Clone)]
pub struct View {
    songs: HashMap<String, Heard>,
    liked: Vec<Track>,
    favorites: HashSet<String>,
    /// From -1 (always skipped) to 1 (a favorite).
    artists: HashMap<String, f64>,
    now: u64,
}

impl View {
    fn new(songs: Vec<Heard>, liked: Vec<Track>, now: u64) -> Self {
        let mut sum: HashMap<String, f64> = HashMap::new();
        let mut add = |t: &Track, v: f64| {
            for (i, n) in names(&t.artist_line()).into_iter().enumerate() {
                *sum.entry(n).or_default() += if i == 0 { v } else { v / 2.0 };
            }
        };
        for h in &songs {
            add(&h.track, (h.plays.min(5.0) - 1.5 * h.skips) * fade(now, h.at, 21.0));
        }
        for (i, t) in liked.iter().take(300).enumerate() {
            add(t, 2.0 / (1.0 + i as f64 / 50.0));
        }
        Self {
            artists: sum.into_iter().map(|(n, v)| (n, v / (v.abs() + 3.0))).collect(),
            favorites: liked.iter().map(|t| t.id.clone()).collect(),
            songs: songs.into_iter().map(|h| (h.track.id.clone(), h)).collect(),
            liked,
            now,
        }
    }

    /// How much the listener takes to the artists named in `line`.
    fn likes(&self, line: &str) -> f64 {
        names(line).iter().filter_map(|n| self.artists.get(n)).copied().fold(0.0, |a: f64, b| if b.abs() > a.abs() { b } else { a })
    }

    fn likes_card(&self, c: &Card) -> f64 {
        self.likes(&format!("{}, {}", c.title, c.subtitle))
    }

    /// Songs to look for others from, each by another artist: the favorite of late, and
    /// some more by chance, so it isn't the same every time.
    pub fn seeds(&self, count: usize) -> Vec<Track> {
        let mut score: HashMap<&str, (&Track, f64)> = HashMap::new();
        for h in self.songs.values() {
            score.insert(&h.track.id, (&h.track, (h.plays.min(4.0) - 2.0 * h.skips) * fade(self.now, h.at, 7.0)));
        }
        for (i, t) in self.liked.iter().take(100).enumerate() {
            score.entry(&t.id).or_insert((t, 0.0)).1 += 1.5 / (1.0 + i as f64 / 15.0);
        }
        let mut best: Vec<(&Track, f64)> = score.into_values().filter(|s| s.1 > 0.0).collect();
        best.sort_by(|a, b| b.1.total_cmp(&a.1).then_with(|| a.0.id.cmp(&b.0.id)));
        let mut by = HashSet::new();
        best.retain(|(t, _)| by.insert(first_artist(t)));
        best.truncate(12);
        let mut out = Vec::new();
        while out.len() < count && !best.is_empty() {
            let mut i = 0;
            if !out.is_empty() {
                let mut at = chance() * best.iter().map(|s| s.1).sum::<f64>();
                while i + 1 < best.len() {
                    at -= best[i].1;
                    if at <= 0.0 {
                        break;
                    }
                    i += 1;
                }
            }
            out.push(best.remove(i).0.clone());
        }
        out
    }

    /// One list from `lists`, each in the order its source thinks best and the first
    /// counting most: songs in several of them, by artists the listener likes, come first;
    /// skipped and just heard ones are left out, and an artist doesn't come twice in a row
    /// if there's another.
    pub fn rank(&self, lists: &[Vec<Track>], without: &HashSet<String>, most: usize) -> Vec<Track> {
        let mut left: Vec<(&Track, f64)> = Vec::new();
        let mut place: HashMap<&str, usize> = HashMap::new();
        for (n, list) in lists.iter().enumerate() {
            for (i, t) in list.iter().enumerate().filter(|(_, t)| !without.contains(&t.id)) {
                let at = *place.entry(&t.id).or_insert_with(|| {
                    left.push((t, 0.0));
                    left.len() - 1
                });
                left[at].1 += if n == 0 { 1.0 } else { 0.7 } / (1.0 + i as f64 / 12.0);
            }
        }
        let mut late = Vec::new();
        left.retain_mut(|(t, s)| {
            *s += 0.6 * self.likes(&t.artist_line()) + if self.favorites.contains(&t.id) { 0.25 } else { 0.0 };
            let Some(h) = self.songs.get(&t.id) else { return true };
            let hours = self.now.saturating_sub(h.at) as f64 / 3600.0;
            if h.skips > h.plays {
                return false;
            }
            if hours < 4.0 {
                late.push((*t).clone());
                return false;
            }
            if hours < 48.0 {
                *s -= 0.4;
            }
            true
        });
        let mut out: Vec<Track> = Vec::new();
        let mut times: HashMap<String, usize> = HashMap::new();
        while out.len() < most && !left.is_empty() {
            let before = |n: usize| out.len().checked_sub(n).map(|i| first_artist(&out[i]));
            let (last, last_but_one) = (before(1), before(2));
            let mut best = (0, f64::NEG_INFINITY);
            for (i, (t, s)) in left.iter().enumerate() {
                let a = first_artist(t);
                let mut s = s - 0.08 * times.get(&a).copied().unwrap_or(0) as f64;
                if last.as_ref() == Some(&a) {
                    s -= 0.8;
                }
                if last_but_one.as_ref() == Some(&a) {
                    s -= 0.3;
                }
                if s > best.1 {
                    best = (i, s);
                }
            }
            let t = left.remove(best.0).0.clone();
            *times.entry(first_artist(&t)).or_default() += 1;
            out.push(t);
        }
        // Better a song again than none.
        if out.len() < 5 {
            late.truncate(most - out.len());
            out.append(&mut late);
        }
        out
    }

    /// Rows, and what's in them, with the listener's artists first; else as they were.
    pub fn order(&self, shelves: Vec<Shelf>) -> Vec<Shelf> {
        let mean = |all: Vec<f64>| if all.is_empty() { 0.0 } else { all.iter().sum::<f64>() / all.len() as f64 };
        let marked = shelves
            .into_iter()
            .map(|mut s| {
                let by = match &mut s.kind {
                    ShelfKind::Cards(cards) => {
                        let by = mean(cards.iter().take(10).map(|c| self.likes_card(c)).collect());
                        *cards = sorted(std::mem::take(cards), |c| self.likes_card(c));
                        by
                    }
                    ShelfKind::Songs { tracks, .. } => {
                        let by = mean(tracks.iter().take(10).map(|t| self.likes(&t.artist_line())).collect());
                        *tracks = sorted(std::mem::take(tracks), |t| self.likes(&t.artist_line()));
                        by
                    }
                };
                (s, by)
            })
            .collect();
        sorted(marked, |(_, by)| *by).into_iter().map(|(s, _)| s).collect()
    }
}

/// The best first, by twentieths: those about as good keep their order.
fn sorted<T>(mut all: Vec<T>, by: impl Fn(&T) -> f64) -> Vec<T> {
    all.sort_by_key(|x| -(by(x) * 20.0).round() as i64);
    all
}

fn fade(now: u64, at: u64, half_days: f64) -> f64 {
    0.5f64.powf(now.saturating_sub(at) as f64 / (half_days * DAY))
}

/// From 0 to 1.
fn chance() -> f64 {
    let mut b = [0u8; 4];
    let _ = getrandom::fill(&mut b);
    f64::from(u32::from_le_bytes(b)) / f64::from(u32::MAX)
}

/// What Home is made from besides the page everyone gets.
#[derive(Default)]
pub struct Found {
    pub seeds: Vec<Track>,
    /// Each seed's Related page.
    pub near: Vec<Vec<Shelf>>,
    /// Radios of the first seeds.
    pub radios: Vec<Vec<Track>>,
    /// Playlists on the pages of the first seeds' artists.
    pub playlists: Vec<Vec<Card>>,
}

/// Home's first rows for this listener: YouTube Music's own suggestions around songs they
/// like, under its own headings.
pub fn for_you(view: &View, found: Found, recent: &[Track]) -> Vec<Shelf> {
    fn row(of: &[Shelf], is: fn(&Target) -> bool) -> Option<&Shelf> {
        of.iter().find(|s| matches!(&s.kind, ShelfKind::Cards(c) if c.first().is_some_and(|c| is(&c.target))))
    }
    let songs = |of: &[Shelf]| {
        of.iter().find_map(|s| match &s.kind {
            ShelfKind::Songs { tracks, .. } if !tracks.is_empty() => Some((s.title.clone(), tracks.clone())),
            _ => None,
        })
    };
    let grid = |title: String, strapline: Option<String>, tracks: Vec<Track>| Shelf { title, strapline, strap_thumb: None, own: false, kind: ShelfKind::Songs { tracks, rows: 4 } };
    let mixed = |is: fn(&Target) -> bool, mut lists: Vec<Vec<Card>>| {
        let rows: Vec<&Shelf> = found.near.iter().filter_map(|n| row(n, is)).collect();
        let title = rows.first()?.title.clone();
        lists.extend(rows.iter().filter_map(|s| if let ShelfKind::Cards(c) = &s.kind { Some(c.clone()) } else { None }));
        Some(Shelf { title, strapline: None, strap_thumb: None, own: false, kind: ShelfKind::Cards(in_turn(lists, 14)) })
    };
    let mut out = Vec::new();
    if !recent.is_empty() {
        let card = |t: &Track| Card {
            title: t.title.clone(),
            subtitle: t.artist_line(),
            thumbs: t.thumbs.clone(),
            links: t.artists.clone(),
            album: t.album.as_ref().map(|a| a.name.clone()),
            target: Target::Song(t.clone()),
            round: false,
        };
        out.push(Shelf { title: "Listen again".into(), strapline: None, strap_thumb: None, own: false, kind: ShelfKind::Cards(recent.iter().take(20).map(card).collect()) });
    }
    let lists: Vec<Vec<Track>> = found.radios.iter().cloned().chain(found.near.iter().filter_map(|n| Some(songs(n)?.1))).collect();
    let picks = view.rank(&lists, &HashSet::new(), 20);
    let shown: HashSet<String> = picks.iter().map(|t| t.id.clone()).collect();
    if !picks.is_empty() {
        out.push(grid("Quick picks".into(), None, picks));
    }
    // "You might also like", under the song it's for.
    let because = |i: usize| {
        let (title, tracks) = songs(found.near.get(i)?)?;
        let tracks = view.rank(&[tracks], &shown, 16);
        (tracks.len() > 3).then(|| grid(title, found.seeds.get(i).map(|t| t.title.clone()), tracks))
    };
    let albums = |i: usize| row(found.near.get(i)?, |t| matches!(t, Target::Album(_))).cloned();
    let rows = [
        mixed(|t| matches!(t, Target::Playlist(_)), found.playlists.clone()),
        because(0),
        mixed(|t| matches!(t, Target::Artist(_)), Vec::new()),
        albums(0),
        because(1),
        albums(1),
    ];
    out.extend(rows.into_iter().flatten());
    out
}

/// The first of each, then the second of each, and so on, everything once.
fn in_turn(lists: Vec<Vec<Card>>, most: usize) -> Vec<Card> {
    let mut seen = HashSet::new();
    let longest = lists.iter().map(Vec::len).max().unwrap_or(0);
    let id = |c: &Card| match &c.target {
        Target::Song(t) => t.id.clone(),
        Target::Album(id) | Target::Playlist(id) | Target::Artist(id) => id.clone(),
    };
    (0..longest).flat_map(|i| lists.iter().filter_map(move |l| l.get(i))).filter(|c| seen.insert(id(c))).take(most).cloned().collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::Link;

    fn by(artist: &str, id: &str) -> Track {
        Track { id: id.into(), title: id.into(), artists: vec![Link { name: artist.into(), id: None }], ..Track::default() }
    }
    fn ids(t: &[Track]) -> Vec<&str> {
        t.iter().map(|t| t.id.as_str()).collect()
    }
    fn new() -> Taste {
        Taste { songs: HashMap::new(), file: PathBuf::new(), version: 0 }
    }
    const NOW: u64 = 1_800_000_000;
    fn view(t: &Taste, now: u64) -> View {
        View::new(t.songs.values().cloned().collect(), Vec::new(), now)
    }

    #[test]
    fn nothing_known_keeps_the_order_but_not_an_artist_twice_in_a_row() {
        let v = view(&new(), NOW);
        let none = HashSet::new();
        assert_eq!(ids(&v.rank(&[vec![by("A", "a1"), by("B", "b1"), by("C", "c1")]], &none, 25)), ["a1", "b1", "c1"]);
        assert_eq!(ids(&v.rank(&[vec![by("A", "a1"), by("A", "a2"), by("B", "b1")]], &none, 25)), ["a1", "b1", "a2"]);
        assert!(v.seeds(3).is_empty());
    }

    #[test]
    fn artists_heard_through_come_first_and_skipped_ones_last() {
        let mut t = new();
        for i in 0..3 {
            t.heard_at(&by("Good", &format!("g{i}")), 0.95, false, NOW);
            t.heard_at(&by("Bad", &format!("x{i}")), 0.05, true, NOW);
        }
        // Something else picked early on isn't a skip.
        t.heard_at(&by("Fine", "f"), 0.05, false, NOW);
        let v = view(&t, NOW + 3 * 86_400);
        assert!(v.likes("Good") > 0.3 && v.likes("Someone, Bad & Co") < -0.3 && v.likes("Fine") == 0.0);
        let list = vec![by("Bad", "n1"), by("New", "n2"), by("Good", "n3"), by("Bad", "x1")];
        assert_eq!(ids(&v.rank(&[list], &HashSet::new(), 25)), ["n3", "n2", "n1"]);
        let seeds = v.seeds(4);
        assert_eq!((seeds.len(), first_artist(&seeds[0]).as_str()), (1, "good"));
    }

    #[test]
    fn songs_just_heard_are_left_out_while_there_are_others() {
        let mut t = new();
        t.heard_at(&by("A", "a"), 1.0, false, NOW);
        let v = view(&t, NOW + 60);
        let many: Vec<Track> = std::iter::once(by("A", "a")).chain((0..6).map(|i| by(&format!("N{i}"), &format!("n{i}")))).collect();
        assert!(!ids(&v.rank(&[many], &HashSet::new(), 25)).contains(&"a"));
        assert_eq!(ids(&v.rank(&[vec![by("A", "a"), by("B", "b")]], &HashSet::new(), 25)), ["b", "a"]);
    }

    #[test]
    fn home_is_for_this_listener() {
        let mut t = new();
        t.heard_at(&by("Arijit", "k"), 1.0, false, NOW);
        let v = view(&t, NOW);
        let card = |title: &str, subtitle: &str, target: Target| Card { title: title.into(), subtitle: subtitle.into(), thumbs: vec![], target, round: false, links: vec![], album: None };
        let cards = |title: &str, c: Vec<Card>| Shelf { title: title.into(), strapline: None, strap_thumb: None, own: false, kind: ShelfKind::Cards(c) };
        let near = vec![
            Shelf { title: "You might also like".into(), strapline: None, strap_thumb: None, own: false, kind: ShelfKind::Songs { tracks: (0..9).map(|i| by(&format!("S{i}"), &format!("s{i}"))).collect(), rows: 4 } },
            cards("Recommended playlists", vec![card("P", "", Target::Playlist("p".into()))]),
            cards("Similar artists", vec![card("Z", "", Target::Artist("z".into()))]),
        ];
        let found = Found { seeds: v.seeds(1), near: vec![near], radios: vec![vec![by("R", "r")]], playlists: vec![vec![card("Official", "", Target::Playlist("o".into()))]] };
        let rows = for_you(&v, found, &[by("Arijit", "k")]);
        assert_eq!(rows.iter().map(|s| s.title.as_str()).collect::<Vec<_>>(), ["Listen again", "Quick picks", "Recommended playlists", "Similar artists"]);
        assert!(matches!(&rows[2].kind, ShelfKind::Cards(c) if c.len() == 2 && c[0].title == "Official"));
        let everyone = vec![
            cards("Rock", vec![card("Rock", "Others", Target::Playlist("1".into()))]),
            cards("Romance", vec![card("Sad", "Others", Target::Playlist("2".into())), card("Love", "Pritam, Arijit", Target::Playlist("3".into()))]),
        ];
        let ordered = v.order(everyone);
        assert_eq!(ordered[0].title, "Romance");
        assert!(matches!(&ordered[0].kind, ShelfKind::Cards(c) if c[0].title == "Love"));
    }
}
