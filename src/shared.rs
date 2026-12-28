//! The liked songs and playlists that are Duotone's own: kept on this computer without an
//! account, and the same on the listener's other devices (`connect.rs`).
//!
//! Each like, playlist and song in one has the time it last changed, and of two versions
//! the later stands, so devices that were apart come to the same whichever hears first.
//! What's taken away stays as a note of when, or another device would bring it back.
//!
//! The phone's end is `lib/data/library.dart`.

use std::collections::{BTreeMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::model::Track;

const FILE: &str = "library.json";
/// Songs and playlists sent in one message.
const AT_ONCE: usize = 400;
const MAX_LISTS: usize = 2000;
const MAX_SONGS: usize = 10_000;

/// A song liked, or in a playlist; without its track, no longer.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Mark {
    /// ms since 1970
    pub at: u64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub track: Option<Track>,
}

#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct List {
    pub name: String,
    /// When it was made, named and put in order; `gone`: deleted.
    pub made: u64,
    pub named: u64,
    pub ordered: u64,
    #[serde(default)]
    pub gone: bool,
    #[serde(default)]
    pub order: Vec<String>,
    #[serde(default)]
    pub songs: BTreeMap<String, Mark>,
}

/// All of a library, or what changed in it.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Library {
    #[serde(default)]
    pub likes: BTreeMap<String, Mark>,
    #[serde(default)]
    pub lists: BTreeMap<String, List>,
}

/// What a library has, in short: two that say the same are the same.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Have {
    pub likes: String,
    pub lists: BTreeMap<String, String>,
}

fn sum(parts: impl Iterator<Item = String>) -> String {
    let mut h = Sha256::new();
    parts.for_each(|p| h.update(p.as_bytes()));
    crate::seal::hex(&h.finalize()[..16])
}

fn marks(m: &BTreeMap<String, Mark>) -> impl Iterator<Item = String> + '_ {
    m.iter().map(|(id, m)| format!("{id} {} {}\n", m.at, m.track.is_some() as u8))
}

/// The later stands; of two at once, the one that's still there.
fn join(ours: &mut BTreeMap<String, Mark>, theirs: BTreeMap<String, Mark>) -> BTreeMap<String, Mark> {
    let mut news = BTreeMap::new();
    for (id, m) in theirs {
        let newer = ours.get(&id).is_none_or(|o| (m.at, m.track.is_some()) > (o.at, o.track.is_some()));
        if newer {
            ours.insert(id.clone(), m.clone());
            news.insert(id, m);
        }
    }
    news
}

impl List {
    /// Its songs that are in it, in order.
    pub fn tracks(&self) -> Vec<(&Track, u64)> {
        self.order.iter().filter_map(|id| self.songs.get(id)).filter_map(|m| Some((m.track.as_ref()?, m.at))).collect()
    }

    pub fn has(&self, id: &str) -> bool {
        self.songs.get(id).is_some_and(|m| m.track.is_some())
    }

    /// Songs the order lacks go last, the first added first; ones no longer there go.
    fn tidy(&mut self) {
        let mut seen = HashSet::new();
        let songs = &self.songs;
        self.order.retain(|id| songs.get(id).is_some_and(|m| m.track.is_some()) && seen.insert(id.clone()));
        let mut rest: Vec<(u64, &String)> = songs.iter().filter(|(id, m)| m.track.is_some() && !seen.contains(*id)).map(|(id, m)| (m.at, id)).collect();
        rest.sort();
        let rest: Vec<String> = rest.into_iter().map(|(_, id)| id.clone()).collect();
        self.order.extend(rest);
    }

    fn sum(&self) -> String {
        let head = format!("{} {} {} {}\n{}\n", self.made, self.named, self.ordered, self.gone as u8, self.order.join(" "));
        sum(std::iter::once(head).chain(marks(&self.songs)))
    }

    /// True when `theirs` changed anything.
    fn join(&mut self, theirs: List) -> bool {
        let was = self.sum();
        self.made = self.made.min(theirs.made);
        if (theirs.named, theirs.gone, &theirs.name) > (self.named, self.gone, &self.name) {
            (self.named, self.gone, self.name) = (theirs.named, theirs.gone, theirs.name);
        }
        join(&mut self.songs, theirs.songs);
        if (theirs.ordered, &theirs.order) > (self.ordered, &self.order) {
            (self.ordered, self.order) = (theirs.ordered, theirs.order);
        }
        self.tidy();
        self.sum() != was
    }
}

/// Ids of songs, and of playlists: a phone's or this computer's.
fn good_list(id: &str) -> bool {
    !id.is_empty() && id.len() <= 40 && id.bytes().all(|b| b.is_ascii_alphanumeric())
}

/// Another device could send anything.
fn clean(m: BTreeMap<String, Mark>) -> BTreeMap<String, Mark> {
    m.into_iter()
        .filter(|(id, _)| crate::jam::is_video_id(id))
        .filter_map(|(id, m)| match m.track {
            None => Some((id, m)),
            Some(t) if t.id == id => Some((id, Mark { at: m.at, track: Some(crate::jam::peer_track(t)?) })),
            Some(_) => None,
        })
        .take(MAX_SONGS)
        .collect()
}

impl Library {
    pub fn is_empty(&self) -> bool {
        self.likes.is_empty() && self.lists.is_empty()
    }

    pub fn have(&self) -> Have {
        Have { likes: sum(marks(&self.likes)), lists: self.lists.iter().map(|(id, l)| (id.clone(), l.sum())).collect() }
    }

    /// What one that has `theirs` could lack.
    pub fn beyond(&self, theirs: &Have) -> Library {
        let ours = self.have();
        Library {
            likes: if ours.likes == theirs.likes { BTreeMap::new() } else { self.likes.clone() },
            lists: self.lists.iter().filter(|(id, _)| ours.lists.get(*id) != theirs.lists.get(*id)).map(|(id, l)| (id.clone(), l.clone())).collect(),
        }
    }

    /// Takes in another's, and says what that changed here.
    fn join(&mut self, theirs: Library) -> Library {
        let mut news = Library { likes: join(&mut self.likes, clean(theirs.likes)), lists: BTreeMap::new() };
        for (id, mut l) in theirs.lists {
            if !good_list(&id) || (self.lists.len() >= MAX_LISTS && !self.lists.contains_key(&id)) {
                continue;
            }
            l.name = l.name.chars().filter(|c| !c.is_control()).take(200).collect();
            l.songs = clean(l.songs);
            l.order.truncate(MAX_SONGS);
            let changed = match self.lists.get_mut(&id) {
                Some(o) => o.join(l),
                None => {
                    l.tidy();
                    self.lists.insert(id.clone(), l);
                    true
                }
            };
            if changed {
                news.lists.insert(id.clone(), self.lists[&id].clone());
            }
        }
        news
    }

    /// In parts no message is too long for.
    pub fn parts(self) -> Vec<Library> {
        let mut out = Vec::new();
        let mut likes = self.likes.into_iter().peekable();
        while likes.peek().is_some() {
            out.push(Library { likes: likes.by_ref().take(AT_ONCE).collect(), ..Default::default() });
        }
        let (mut part, mut n) = (Library::default(), 0);
        for (id, l) in self.lists {
            if n > 0 && n + l.songs.len() > AT_ONCE {
                out.push(std::mem::take(&mut part));
                n = 0;
            }
            n += l.songs.len() + 1;
            part.lists.insert(id, l);
        }
        if !part.is_empty() {
            out.push(part);
        }
        out
    }
}

pub struct Shared {
    all: Library,
    file: PathBuf,
    /// The latest time anything here has: a change made here is later, whatever the clock says.
    last: u64,
    /// Changed here, for the other devices.
    news: Library,
    /// Anything changed, for the screen.
    changed: bool,
}

impl Shared {
    pub fn load(dir: &Path) -> Self {
        let file = dir.join(FILE);
        let all: Library = match std::fs::read(&file) {
            Ok(b) => serde_json::from_slice(&b).unwrap_or_else(|e| {
                // Kept aside rather than written over.
                log::warn!("library: {e}");
                let _ = std::fs::rename(&file, dir.join("library.broken.json"));
                Library::default()
            }),
            Err(_) => Library::default(),
        };
        let mut s = Self { all, file, last: 0, news: Library::default(), changed: false };
        s.last = s.latest();
        s
    }

    fn latest(&self) -> u64 {
        let songs = |m: &BTreeMap<String, Mark>| m.values().map(|m| m.at).max().unwrap_or(0);
        let lists = self.all.lists.values().map(|l| l.named.max(l.ordered).max(songs(&l.songs))).max();
        songs(&self.all.likes).max(lists.unwrap_or(0))
    }

    fn now(&mut self) -> u64 {
        self.last = (self.last + 1).max(crate::unix_secs() * 1000);
        self.last
    }

    pub fn library(&self) -> &Library {
        &self.all
    }

    pub fn liked(&self, id: &str) -> bool {
        self.all.likes.get(id).is_some_and(|m| m.track.is_some())
    }

    /// The one liked last first.
    pub fn likes(&self) -> Vec<Track> {
        let mut all: Vec<(u64, &Track)> = self.all.likes.values().filter_map(|m| Some((m.at, m.track.as_ref()?))).collect();
        all.sort_by(|a, b| (b.0, &a.1.id).cmp(&(a.0, &b.1.id)));
        all.into_iter().map(|(_, t)| t.clone()).collect()
    }

    /// The playlists that are there, the newest first.
    pub fn lists(&self) -> Vec<(&String, &List)> {
        let mut all: Vec<_> = self.all.lists.iter().filter(|(_, l)| !l.gone).collect();
        all.sort_by(|a, b| (b.1.made, a.0).cmp(&(a.1.made, b.0)));
        all
    }

    pub fn list(&self, id: &str) -> Option<&List> {
        self.all.lists.get(id).filter(|l| !l.gone)
    }

    pub fn like(&mut self, tracks: &[Track]) {
        // The first of them is to be on top.
        for t in tracks.iter().rev().filter(|t| crate::jam::is_video_id(&t.id)) {
            if !self.liked(&t.id) {
                let m = Mark { at: self.now(), track: Some(t.clone()) };
                self.news.likes.insert(t.id.clone(), m.clone());
                self.all.likes.insert(t.id.clone(), m);
            }
        }
        self.keep();
    }

    pub fn unlike<'a>(&mut self, ids: impl IntoIterator<Item = &'a str>) {
        for id in ids {
            if self.liked(id) {
                let m = Mark { at: self.now(), track: None };
                self.news.likes.insert(id.to_owned(), m.clone());
                self.all.likes.insert(id.to_owned(), m);
            }
        }
        self.keep();
    }

    pub fn create(&mut self, name: &str, tracks: &[Track]) -> String {
        let at = self.now();
        let id = format!("{at}{}", crate::seal::hex(&random()));
        self.all.lists.insert(id.clone(), List { name: name.to_owned(), made: at, named: at, ordered: at, ..Default::default() });
        self.change(&id, |_, _| {});
        self.add(&id, tracks);
        id
    }

    fn change(&mut self, id: &str, f: impl FnOnce(&mut List, u64)) {
        let at = self.now();
        let Some(l) = self.all.lists.get_mut(id).filter(|l| !l.gone) else { return };
        f(l, at);
        l.tidy();
        self.news.lists.insert(id.to_owned(), l.clone());
        self.keep();
    }

    pub fn rename(&mut self, id: &str, name: &str) {
        self.change(id, |l, at| (l.name, l.named) = (name.to_owned(), at));
    }

    pub fn delete(&mut self, id: &str) {
        // Its songs go with it, so a deleted playlist takes no room.
        self.change(id, |l, at| {
            (l.gone, l.named) = (true, at);
            l.songs.clear();
        });
    }

    /// At its end; those it has stay where they are.
    pub fn add(&mut self, id: &str, tracks: &[Track]) {
        let start = self.now();
        self.last += tracks.len() as u64;
        self.change(id, |l, _| {
            for (i, t) in tracks.iter().filter(|t| crate::jam::is_video_id(&t.id)).enumerate() {
                if !l.has(&t.id) {
                    l.songs.insert(t.id.clone(), Mark { at: start + i as u64, track: Some(t.clone()) });
                }
            }
        });
    }

    pub fn remove(&mut self, id: &str, songs: &[String]) {
        self.change(id, |l, at| {
            for s in songs {
                if l.has(s) {
                    l.songs.insert(s.clone(), Mark { at, track: None });
                }
            }
        });
    }

    pub fn reorder(&mut self, id: &str, order: Vec<String>) {
        self.change(id, |l, at| (l.order, l.ordered) = (order, at));
    }

    /// Takes in what another device has, and says what that changed here.
    pub fn take_in(&mut self, theirs: Library) -> Library {
        let news = self.all.join(theirs);
        if !news.is_empty() {
            self.last = self.last.max(self.latest());
            self.save();
            self.changed = true;
        }
        news
    }

    /// What was changed here since the last time, to tell the other devices.
    pub fn news(&mut self) -> Option<Library> {
        (!self.news.is_empty()).then(|| std::mem::take(&mut self.news))
    }

    pub fn changed(&mut self) -> bool {
        std::mem::take(&mut self.changed)
    }

    fn keep(&mut self) {
        if !self.news.is_empty() {
            self.save();
            self.changed = true;
        }
    }

    /// Written whole, on a thread of its own; the last one started wins.
    fn save(&self) {
        static STARTED: AtomicU64 = AtomicU64::new(0);
        static WRITTEN: Mutex<u64> = Mutex::new(0);
        let n = STARTED.fetch_add(1, Ordering::Relaxed) + 1;
        let (all, file) = (self.all.clone(), self.file.clone());
        std::thread::spawn(move || {
            let mut written = WRITTEN.lock().unwrap_or_else(|e| e.into_inner());
            if *written > n {
                return;
            }
            let part = file.with_extension("part");
            let done = serde_json::to_vec(&all).map_err(std::io::Error::from).and_then(|b| std::fs::write(&part, b)).and_then(|()| std::fs::rename(&part, &file));
            match done {
                Ok(()) => *written = n,
                Err(e) => log::warn!("library: saving: {e}"),
            }
        });
    }

    /// The app is closing: what's still being written is written now.
    pub fn flush(&self) {
        if !self.all.is_empty()
            && let Ok(b) = serde_json::to_vec(&self.all)
        {
            let part = self.file.with_extension("last");
            if let Err(e) = std::fs::write(&part, b).and_then(|()| std::fs::rename(&part, &self.file)) {
                log::warn!("library: saving: {e}");
            }
        }
    }
}

fn random() -> [u8; 3] {
    let mut b = [0; 3];
    getrandom::fill(&mut b).expect("the system's random numbers");
    b
}

/// The ids `tracks` have, by which rows are told apart: a song taken out and added again is
/// another row.
pub fn row_ids(list: &List) -> Vec<Option<String>> {
    list.tracks().iter().map(|(t, at)| Some(format!("{}@{at}", t.id))).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn song(n: u32) -> Track {
        Track { id: format!("song{n:07}"), title: format!("Song {n}"), ..Default::default() }
    }

    fn new(name: &str) -> Shared {
        let dir = std::env::temp_dir().join(format!("duotone-shared-{}-{name}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let _ = std::fs::remove_file(dir.join(FILE));
        Shared::load(&dir)
    }

    fn swap(a: &mut Shared, b: &mut Shared) {
        let (x, y) = (a.library().beyond(&b.library().have()), b.library().beyond(&a.library().have()));
        for p in x.parts() {
            b.take_in(p);
        }
        for p in y.parts() {
            a.take_in(p);
        }
        assert_eq!(a.library().have(), b.library().have());
        assert!(a.library().beyond(&b.library().have()).is_empty());
    }

    fn titles(s: &Shared, id: &str) -> Vec<String> {
        s.list(id).unwrap().tracks().iter().map(|(t, _)| t.title.clone()).collect()
    }

    #[test]
    fn two_that_were_apart_come_to_the_same() {
        let (mut a, mut b) = (new("apart-a"), new("apart-b"));
        a.like(&[song(1), song(2)]);
        b.like(&[song(3)]);
        let id = a.create("Road", &[song(1), song(2), song(3)]);
        swap(&mut a, &mut b);
        assert_eq!(b.likes().len(), 3);
        assert_eq!(titles(&b, &id), ["Song 1", "Song 2", "Song 3"]);
        // Each changes it while they're apart.
        a.reorder(&id, vec![song(3).id, song(1).id, song(2).id]);
        a.unlike([song(3).id.as_str()]);
        b.add(&id, &[song(4), song(1)]);
        b.remove(&id, &[song(2).id]);
        swap(&mut a, &mut b);
        assert_eq!(titles(&a, &id), ["Song 3", "Song 1", "Song 4"]);
        assert_eq!(titles(&a, &id), titles(&b, &id));
        assert!(!b.liked(&song(3).id));
    }

    #[test]
    fn deleted_stays_deleted_and_a_song_can_come_back() {
        let (mut a, mut b) = (new("gone-a"), new("gone-b"));
        let id = a.create("Road", &[song(1)]);
        swap(&mut a, &mut b);
        b.remove(&id, &[song(1).id]);
        b.add(&id, &[song(1)]);
        swap(&mut a, &mut b);
        assert_eq!(titles(&a, &id), ["Song 1"]);
        a.delete(&id);
        swap(&mut a, &mut b);
        assert!(b.list(&id).is_none() && b.lists().is_empty());
    }

    #[test]
    fn a_change_here_beats_what_was_seen_whatever_the_clock() {
        let mut a = new("clock");
        let ahead = crate::unix_secs() * 1000 + 9_000_000;
        let theirs = Library { likes: [(song(1).id, Mark { at: ahead, track: Some(song(1)) })].into(), ..Default::default() };
        assert!(!a.take_in(theirs.clone()).is_empty());
        a.unlike([song(1).id.as_str()]);
        assert!(a.take_in(theirs).is_empty());
        assert!(!a.liked(&song(1).id));
    }

    #[test]
    fn nonsense_from_another_device_is_left_out() {
        let mut a = new("nonsense");
        let theirs = Library {
            likes: [("short".to_owned(), Mark { at: 1, track: Some(Track { id: "short".into(), ..Default::default() }) }), (song(1).id, Mark { at: 1, track: Some(song(2)) })].into(),
            lists: [("../x".to_owned(), List::default())].into(),
        };
        assert!(a.take_in(theirs).is_empty());
    }

    /// The same is in the phone's `test/library_test.dart`.
    #[test]
    fn the_phone_counts_the_same() {
        let l = List { name: "Road".into(), made: 5, named: 6, ordered: 7, gone: false, order: vec![song(2).id, song(1).id], songs: [(song(1).id, Mark { at: 8, track: Some(song(1)) }), (song(2).id, Mark { at: 9, track: Some(song(2)) }), (song(3).id, Mark { at: 10, track: None })].into() };
        let lib = Library { likes: l.songs.clone(), lists: [("abc".to_owned(), l)].into() };
        let have = lib.have();
        assert_eq!([have.likes.as_str(), have.lists["abc"].as_str()], ["309a2f14c29aac89b1f6eab2d344a253", "854cd9b53a6559ff3c1ddc1e5a7b1a95"]);
    }
}
