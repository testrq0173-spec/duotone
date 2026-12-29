//! The listener's own liked songs and playlists (`shared.rs`): shown, played and changed as
//! an account's are, but kept here and on their other devices, signed in or not.
//!
//! Each has an id no playlist of YouTube Music's has. Loads of one are answered from here,
//! and what YouTube Music would be told of an edit is done here instead (`send`). Signed
//! out, Liked songs are these too. Signed in, songs liked here go to both, and the ones
//! liked on another device have a playlist of their own: the account isn't changed for them.

use std::collections::HashSet;

use super::lists::LIKED_MUSIC;
use super::{App, LibTab, Page};
use crate::backend::{Collection, Library, Req};
use crate::connect::Whom;
use crate::model::{Card, Target, Track};
use crate::shared::{Have, Library as Changes};

const PREFIX: &str = "DUO-";
const LIKES: &str = "DUO-likes";

pub(super) fn is_own(id: &str) -> bool {
    id.starts_with(PREFIX)
}

/// One songs can be added to.
pub(super) fn takes_songs(id: &str) -> bool {
    is_own(id) && id != LIKES
}

fn key(id: &str) -> Option<&str> {
    id.strip_prefix(PREFIX)
}

impl App {
    /// Whether playlist `id`, if `owned`, can be changed: the account's needs a sign-in.
    pub(super) fn may_edit(&self, id: &str, owned: bool) -> bool {
        owned && (self.logged_in || takes_songs(id))
    }

    pub(super) fn own_collection(&self, id: &str) -> Option<Collection> {
        let likes = id == LIKES || (id == LIKED_MUSIC && !self.logged_in);
        let (title, tracks, set_ids) = if likes {
            let tracks = self.shared.likes();
            let title = if id == LIKES { crate::tr!("own-likes") } else { crate::tr!("nav-liked-songs") };
            let none = vec![None; tracks.len()];
            (title.to_owned(), tracks, none)
        } else {
            let l = self.shared.list(key(id)?)?;
            (l.name.clone(), l.tracks().into_iter().map(|(t, _)| t.clone()).collect(), crate::shared::row_ids(l))
        };
        Some(Collection {
            id: id.to_owned(),
            is_album: false,
            save_id: None,
            mix: None,
            title,
            subtitle: "Duotone".to_owned(),
            artists: Vec::new(),
            description: None,
            thumbs: tracks.first().map(|t: &Track| t.thumbs.clone()).unwrap_or_default(),
            count: Some(tracks.len() as u64),
            tracks,
            set_ids,
            owned: !likes,
            sorts: Vec::new(),
        })
    }

    fn own_cards(&self) -> Vec<Card> {
        let card = |id: String, title: &str, n: usize, first: Option<&Track>| Card {
            title: title.to_owned(),
            subtitle: format!("Duotone • {}", crate::tr!("status-songs", count = n)),
            thumbs: first.map(|t| t.thumbs.clone()).unwrap_or_default(),
            target: Target::Playlist(id),
            round: false,
            links: Vec::new(),
            album: None,
        };
        let mut all = Vec::new();
        // Signed out, Library › Songs has them.
        let likes = if self.logged_in { self.shared.likes() } else { Vec::new() };
        if !likes.is_empty() {
            all.push(card(LIKES.to_owned(), crate::tr!("own-likes"), likes.len(), likes.first()));
        }
        for (id, l) in self.shared.lists() {
            let id = format!("{PREFIX}{id}");
            if !self.deleting_soon(&id) {
                let tracks = l.tracks();
                all.push(card(id, &l.name, tracks.len(), tracks.first().map(|t| t.0)));
            }
        }
        all
    }

    /// These come before the account's playlists, in the sidebar, Library and dialogs.
    pub(super) fn mix_in_own_cards(&mut self) {
        let own = self.own_cards();
        if !self.logged_in && self.library.is_none() {
            self.library = Some(Library::default());
        }
        for cards in self.library.as_mut().map(|l| &mut l.playlists).into_iter().chain(self.sidebar_cache.as_mut()) {
            cards.retain(|c| !matches!(&c.target, Target::Playlist(id) if is_own(id)));
            cards.splice(0..0, own.iter().cloned());
        }
    }

    /// The hearts of songs liked in Duotone, besides those of the account's.
    pub(super) fn own_hearts(&mut self) {
        let now: HashSet<String> = self.shared.library().likes.iter().filter(|(id, m)| m.track.is_some() && !self.unliking_soon(id)).map(|(id, _)| id.clone()).collect();
        let account = if self.logged_in { self.lists.get(LIKED_MUSIC) } else { None };
        let gone: Vec<String> = self.own_liked.difference(&now).filter(|id| !account.is_some_and(|o| o.c.tracks.iter().any(|t| t.id == **id))).cloned().collect();
        for id in gone {
            self.liked.remove(&id);
        }
        self.liked.extend(now.iter().cloned());
        self.own_liked = now;
    }

    /// Something of them changed, here or on another device: what's on screen follows.
    pub(super) fn show_own(&mut self) {
        self.mix_in_own_cards();
        for id in self.lists.ids() {
            if is_own(&id) && self.own_collection(&id).is_none() {
                self.lists.forget(&id);
                self.leave_playlist(&id);
            } else if is_own(&id) || (id == LIKED_MUSIC && !self.logged_in) {
                self.load_list(&id, false, true);
            }
        }
        self.own_hearts();
        // Picked rows go by number.
        if self.page_list().is_some_and(is_own) {
            self.selection.clear();
        }
    }

    /// Every frame: what changed here goes to the other devices and the screen.
    pub(super) fn own_tick(&mut self) {
        if let Some(news) = self.shared.news() {
            self.connect.tell_library(Whom::But(None), news);
        }
        if self.shared.changed() {
            self.show_own();
        }
    }

    pub(super) fn own_syncs(&mut self, id: &str) {
        self.connect.tell_have(id, self.shared.library().have());
    }

    /// Another device says what it has: it gets what that lacks.
    pub(super) fn own_lacking(&mut self, id: String, theirs: &Have) {
        self.connect.tell_library(Whom::Only(id), self.shared.library().beyond(theirs));
    }

    pub(super) fn own_arrived(&mut self, id: String, theirs: Changes) {
        let news = self.shared.take_in(theirs);
        // A third device may not be connected to the one it came from.
        self.connect.tell_library(Whom::But(Some(id)), news);
    }

    /// Asks YouTube Music for `req`, or does it here when it's about something of these.
    pub(super) fn send(&mut self, req: Req) {
        if let Some(req) = self.done_here(req) {
            self.backend.request(req);
        }
    }

    /// What's left of `req` for YouTube Music.
    pub(super) fn done_here(&mut self, req: Req) -> Option<Req> {
        let unliked: Vec<String> = match &req {
            Req::RemoveFromPlaylist { playlist_id, items } if is_own(playlist_id) => {
                let songs: Vec<String> = items.iter().map(|(id, _)| id.clone()).collect();
                self.shared.remove(key(playlist_id)?, &songs);
                return None;
            }
            Req::DeletePlaylist(id) if is_own(id) => {
                self.shared.delete(key(id)?);
                return None;
            }
            Req::Like { video_id, like: false } | Req::RemoveRating { video_id, .. } | Req::Dislike { video_id, .. } => vec![video_id.clone()],
            Req::LikeMany { video_ids, like: false, versions } => video_ids.iter().chain(versions.stand_ins.values()).cloned().collect(),
            Req::UnlikeBoth { song, video } => vec![song.clone(), video.clone()],
            Req::Like { .. } | Req::LikeMany { .. } => Vec::new(),
            _ => return Some(req),
        };
        self.shared.unlike(unliked.iter().map(String::as_str));
        if self.logged_in {
            return Some(req);
        }
        // Done: nothing is going to answer that would end these.
        for id in &unliked {
            self.lists.edits.forget_like_edit(id);
        }
        None
    }

    pub(super) fn own_add(&mut self, id: &str, tracks: &[Track]) {
        if let Some(k) = key(id) {
            self.shared.add(k, tracks);
            self.toast(crate::tr!("status-playlist-added"));
        }
    }

    pub(super) fn own_create(&mut self, name: &str, tracks: &[Track]) {
        let id = self.shared.create(name, tracks);
        self.show_own();
        if tracks.is_empty() {
            self.go(Page::Playlist(format!("{PREFIX}{id}")));
        } else {
            self.toast(crate::tr!("status-playlist-added"));
        }
    }

    pub(super) fn own_rename(&mut self, id: &str, name: &str) {
        if let Some(k) = key(id) {
            self.shared.rename(k, name);
        }
    }

    pub(super) fn own_order(&mut self, id: &str) {
        let order = self.lists.get(id).map(|o| o.c.tracks.iter().map(|t| t.id.clone()).collect());
        if let (Some(k), Some(order)) = (key(id), order) {
            self.shared.reorder(k, order);
        }
    }

    /// Whether it has the song, one about to be taken out aside.
    pub(super) fn own_has(&self, id: &str, song: &str) -> bool {
        key(id).and_then(|k| self.shared.list(k)).is_some_and(|l| l.has(song)) && !self.removal_pending(id, song)
    }
}

impl LibTab {
    /// Nothing of it is there signed out.
    pub(super) fn needs_account(self) -> bool {
        !matches!(self, Self::Playlists | Self::Songs | Self::History | Self::Downloads)
    }
}
