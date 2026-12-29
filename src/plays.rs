//! What was played on this computer, newest first: the History of a listener who isn't
//! signed in, which YouTube Music doesn't keep. It stays on this computer (`plays.json`).

use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};

use crate::model::Track;

const FILE: &str = "plays.json";
const MOST: usize = 500;

pub struct Plays {
    tracks: Vec<Track>,
    file: PathBuf,
}

impl Plays {
    pub fn load(dir: &Path) -> Self {
        let file = dir.join(FILE);
        let tracks = match std::fs::read(&file) {
            Ok(b) => serde_json::from_slice(&b).unwrap_or_else(|e| {
                log::warn!("plays: {e}");
                Vec::new()
            }),
            Err(_) => Vec::new(),
        };
        Self { tracks, file }
    }

    pub fn tracks(&self) -> &[Track] {
        &self.tracks
    }

    /// `t` is what plays now: it goes first, once.
    pub fn add(&mut self, t: &Track) {
        self.tracks.retain(|p| p.id != t.id);
        self.tracks.insert(0, t.clone());
        self.tracks.truncate(MOST);
        self.save();
    }

    /// Written whole, on a thread of its own; the last one started wins.
    fn save(&self) {
        static STARTED: AtomicU64 = AtomicU64::new(0);
        static WRITTEN: Mutex<u64> = Mutex::new(0);
        let n = STARTED.fetch_add(1, Ordering::Relaxed) + 1;
        let (tracks, file) = (self.tracks.clone(), self.file.clone());
        std::thread::spawn(move || {
            let mut written = WRITTEN.lock().unwrap_or_else(|e| e.into_inner());
            if *written > n {
                return;
            }
            let part = file.with_extension("part");
            let done = serde_json::to_vec(&tracks).map_err(std::io::Error::from).and_then(|b| std::fs::write(&part, b)).and_then(|()| std::fs::rename(&part, &file));
            match done {
                Ok(()) => *written = n,
                Err(e) => log::warn!("plays: saving: {e}"),
            }
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_newest_play_is_first_and_each_song_is_there_once() {
        let dir = std::env::temp_dir().join(format!("duotone-plays-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let mut p = Plays::load(&dir);
        assert!(p.tracks().is_empty());
        for id in ["a", "b", "a"] {
            p.add(&Track { id: id.into(), title: id.into(), ..Track::default() });
        }
        let ids = |p: &Plays| p.tracks().iter().map(|t| t.id.clone()).collect::<Vec<_>>();
        assert_eq!(ids(&p), ["a", "b"]);
        let end = std::time::Instant::now() + std::time::Duration::from_secs(5);
        while ids(&Plays::load(&dir)) != ["a", "b"] {
            assert!(std::time::Instant::now() < end, "never written");
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        for i in 0..MOST + 5 {
            p.tracks.push(Track { id: i.to_string(), ..Track::default() });
        }
        p.add(&Track { id: "c".into(), ..Track::default() });
        assert_eq!((p.tracks().len(), p.tracks()[0].id.as_str()), (MOST, "c"));
        let _ = std::fs::remove_dir_all(&dir);
    }
}
