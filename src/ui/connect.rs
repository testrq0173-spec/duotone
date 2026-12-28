//! Duotone's other devices on this network (`connect.rs`): picking one to play on, showing
//! and steering what it plays, and doing what one of them asks of this computer.
//!
//! While another device is controlled, the queue here is a copy of its queue. The app
//! works on the copy as ever, and what changed goes there: a song that would start here
//! starts there (`play_away`), and a queue that changed is sent (`tick`). Play, pause,
//! seeks and the volume go through the audio handle (`AudioHandle::set_away`).

use std::collections::HashMap;
use std::hash::{Hash, Hasher};
use std::time::{Duration, Instant};

use egui::{Rect, Sense, Ui, pos2, vec2};

use super::{Action, App, Repeat, Sleep, dev_var, notes, widgets};
use crate::audio::AudioCmd;
use crate::connect::{Cmd, Connect, Device, Event, Kind, Outlet, Play, QUEUE_BEFORE, QUEUE_MAX};
use crate::model::Track;
use crate::theme;

/// How far a position may be from where it was expected before the others are told.
const JUMP_MS: u64 = 700;
const TELL_EVERY: Duration = Duration::from_secs(5);
/// A device lost for no longer than this is controlled again when it's back.
const COMES_BACK: Duration = Duration::from_secs(60);

pub struct Session {
    /// Settings: found by, and open to, other devices.
    pub on: bool,
    net: Option<Connect>,
    failed: bool,
    pub devices: Vec<Device>,
    /// What each says it plays, and when it said so.
    plays: HashMap<String, (Play, Instant)>,
    /// The device controlled from here.
    to: Option<Outlet>,
    /// The songs both have, and the repeat mode, as last known: a difference is ours.
    synced: u64,
    repeat: Repeat,
    /// Last request done for each device.
    done: HashMap<String, u64>,
    /// Devices asking to be let in.
    asking: Vec<(String, String, String)>,
    /// Picked here, and not let in there yet.
    waiting: Option<String>,
    /// The code the one asked shows too.
    code: String,
    lost: Option<(String, Instant)>,
    told: Option<(Play, u64, Instant)>,
}

impl Session {
    pub fn new(on: bool) -> Self {
        Self {
            on,
            net: None,
            failed: false,
            devices: Vec::new(),
            plays: HashMap::new(),
            to: None,
            synced: 0,
            repeat: Repeat::Off,
            done: HashMap::new(),
            asking: Vec::new(),
            waiting: None,
            code: String::new(),
            lost: None,
            told: None,
        }
    }

    /// Another device plays, and this one controls it.
    pub fn away(&self) -> bool {
        self.to.is_some()
    }

    pub fn is_to(&self, id: &str) -> bool {
        self.to.as_ref().is_some_and(|t| t.to == id)
    }

    pub fn ask(&self, cmd: Cmd) {
        if let Some(to) = &self.to {
            to.send(cmd);
        }
    }

    /// What of the library changed, to those who keep theirs the same.
    pub fn tell_library(&self, to: crate::connect::Whom, library: crate::shared::Library) {
        if let Some(n) = self.net.as_ref().filter(|_| !library.is_empty()) {
            n.library(to, library);
        }
    }

    pub fn tell_have(&self, to: &str, have: crate::shared::Have) {
        if let Some(n) = &self.net {
            n.have(Some(to), have);
        }
    }

    fn name_of(&self, id: &str) -> String {
        self.devices.iter().find(|d| d.id == id).map_or_else(|| "Duotone".to_owned(), |d| d.name.clone())
    }

    /// The device controlled, by name and kind.
    pub fn target(&self) -> Option<(String, Kind)> {
        let id = &self.to.as_ref()?.to;
        Some((self.name_of(id), self.devices.iter().find(|d| d.id == *id).map_or(Kind::Phone, |d| d.kind)))
    }
}

/// Where `p` has got to, `at` being when it was so.
fn position(p: &Play, at: Instant) -> u64 {
    let moved = if p.playing && !p.loading { at.elapsed().as_millis() as u64 } else { 0 };
    if p.dur > 0 { (p.pos + moved).min(p.dur) } else { p.pos + moved }
}

/// The part of the queue other devices get, and the current song's place in it.
fn part(app: &App) -> (&[super::queue::Entry], usize) {
    let all = &app.queue.entries;
    let i = app.queue.index.unwrap_or(0);
    let from = if all.len() <= QUEUE_MAX { 0 } else { i.saturating_sub(QUEUE_BEFORE).min(all.len() - QUEUE_MAX) };
    (&all[from..(from + QUEUE_MAX).min(all.len())], i - from)
}

fn fingerprint<'a>(ids: impl Iterator<Item = &'a str>) -> u64 {
    let mut h = std::collections::hash_map::DefaultHasher::new();
    for id in ids {
        id.hash(&mut h);
    }
    h.finish()
}

fn sig(app: &App) -> u64 {
    fingerprint(part(app).0.iter().map(|e| e.track.id.as_str()))
}

fn songs(app: &App) -> (Vec<Track>, usize) {
    let (entries, index) = part(app);
    (entries.iter().map(|e| e.track.clone()).collect(), index)
}

fn to_net(r: Repeat) -> crate::connect::Repeat {
    match r {
        Repeat::Off => crate::connect::Repeat::Off,
        Repeat::All => crate::connect::Repeat::All,
        Repeat::One => crate::connect::Repeat::One,
    }
}

fn from_net(r: crate::connect::Repeat) -> Repeat {
    match r {
        crate::connect::Repeat::Off => Repeat::Off,
        crate::connect::Repeat::All => Repeat::All,
        crate::connect::Repeat::One => Repeat::One,
    }
}

pub fn tick(app: &mut App, ctx: &egui::Context) {
    if app.connect.on && app.connect.net.is_none() && !app.connect.failed {
        let wake = ctx.clone();
        let name = gethostname::gethostname().to_string_lossy().into_owned();
        match Connect::start(app.backend.data_dir(), name, move || wake.request_repaint()) {
            Ok(net) => app.connect.net = Some(net),
            Err(e) => {
                log::warn!("connect: {e:#}");
                app.connect.failed = true;
            }
        }
    } else if !app.connect.on && app.connect.net.is_some() {
        here(app);
        app.connect = Session::new(false);
    }
    while let Some(e) = app.connect.net.as_ref().and_then(Connect::try_recv) {
        on_event(app, e);
    }
    if app.connect.away() {
        follow(app);
    }
    tell(app);
}

fn on_event(app: &mut App, e: Event) {
    let s = &mut app.connect;
    match e {
        Event::Devices(d) => s.devices = d,
        Event::Ask { id, name, code } => {
            // Dev hook, for a test with no one to click.
            if cfg!(debug_assertions) && dev_var("YTM_CONNECT_ALLOW").is_some() {
                if let Some(n) = &s.net {
                    n.answer(&id, true, true);
                }
                return;
            }
            s.asking.retain(|a| a.0 != id);
            s.asking.push((id, name, code));
        }
        Event::Asking { id, code } => {
            if s.waiting.as_ref() == Some(&id) {
                let name = s.name_of(&id);
                app.toast(crate::tr!("connect-code", name = name.as_str(), code = code.as_str()));
                app.connect.code = code;
            }
        }
        Event::Syncs(id) => app.own_syncs(&id),
        Event::Have(id, have) => app.own_lacking(id, &have),
        Event::Library(id, library) => app.own_arrived(id, library),
        Event::Ready(id) => {
            let back = s.lost.take_if(|l| l.0 == id).is_some_and(|l| l.1.elapsed() < COMES_BACK);
            if s.waiting.take_if(|w| *w == id).is_some() {
                control(app, &id);
            } else if back && !app.playing() && !app.buffering && !app.connect.away() {
                steer(app, &id, false);
            }
        }
        Event::Denied(id) => {
            if s.waiting.take_if(|w| *w == id).is_some() {
                let name = s.name_of(&id);
                app.toast(crate::tr!("connect-denied", name = name.as_str()));
            }
        }
        Event::State(id, p) => {
            let news = s.is_to(&id) && s.to.as_ref().is_some_and(|t| p.n >= t.sent());
            s.plays.insert(id, (p, Instant::now()));
            if news {
                show(app);
            }
        }
        Event::Lost(id) => {
            s.plays.remove(&id);
            s.done.remove(&id);
            s.asking.retain(|a| a.0 != id);
            if s.is_to(&id) {
                let name = s.name_of(&id);
                s.lost = Some((id, Instant::now()));
                stay(app, false);
                app.toast(crate::tr!("connect-lost", name = name.as_str()));
            }
        }
        Event::Cmd { from, n, cmd } => {
            s.done.insert(from, n);
            // Even one that changes nothing is answered: the other waits to hear it's done.
            s.told = None;
            do_as_asked(app, cmd);
        }
    }
}

// ---- Being controlled

fn do_as_asked(app: &mut App, cmd: Cmd) {
    if app.jam.guest() {
        return;
    }
    // This one is controlling another itself: only a queue to play here ends that.
    if app.connect.away() && !matches!(cmd, Cmd::Play { .. }) {
        return;
    }
    match cmd {
        Cmd::Play { tracks, index, pos, playing } => {
            stay(app, false);
            app.note_where_left();
            app.left_from = None;
            app.drop_pending_play();
            app.queue_source = None;
            app.queue_list = None;
            app.radio_pending = None;
            app.queue.adopt(tracks, index, None);
            app.video_choice = None;
            app.playing_as = None;
            app.recoveries = 0;
            let at = Duration::from_millis(pos);
            if playing {
                app.play_current_at(at, true);
            } else {
                hold(app, at);
            }
            app.prefetch_next();
        }
        Cmd::Queue { tracks, index } => {
            let Some(id) = app.current_id().map(str::to_owned) else { return };
            // The song may have moved on meanwhile.
            let at = if tracks.get(index).is_some_and(|t| t.id == id) { Some(index) } else { tracks.iter().position(|t| t.id == id) };
            let Some(at) = at else { return };
            if fingerprint(tracks.iter().map(|t| t.id.as_str())) != sig(app) {
                app.queue.adopt(tracks, at, None);
                app.queue_list = None;
            } else if tracks.len() == app.queue.entries.len() {
                app.queue.index = Some(at);
            }
            app.top_up();
            app.prefetch_next();
        }
        Cmd::Pause => {
            if app.resume_at.is_none() {
                app.audio.send(AudioCmd::Pause);
            }
        }
        Cmd::Resume => {
            if app.resume_at.is_some() {
                app.toggle();
            } else {
                app.audio.send(AudioCmd::Resume);
            }
        }
        Cmd::Seek { pos } => app.apply(Action::Seek(pos as f32 / 1000.0)),
        Cmd::Next => app.next(),
        Cmd::Prev => app.prev(),
        Cmd::Volume { v } => app.audio.set_volume(v),
        Cmd::Repeat { mode } => app.queue.repeat = from_net(mode),
    }
}

/// The current song, waiting at `at` to be played.
fn hold(app: &mut App, at: Duration) {
    let Some(t) = app.current().cloned() else { return };
    app.generation = app.alloc_generation();
    app.audio.status.wanted_gen.store(app.generation, std::sync::atomic::Ordering::Relaxed);
    app.clear_staged();
    app.audio.send(AudioCmd::Stop);
    app.buffering = false;
    app.ended = false;
    app.audio.status.duration_ms.store(t.duration.map_or(0, |d| d as u64 * 1000), std::sync::atomic::Ordering::Relaxed);
    app.audio.status.position_ms.store(at.as_millis() as u64, std::sync::atomic::Ordering::Relaxed);
    app.resume_at = Some(at);
    app.resume_counts = at.is_zero();
    app.request_art();
    app.show_in_media(&t);
    app.refresh_lyrics(t);
}

/// Tells the others what plays here, when that isn't what they think.
fn tell(app: &mut App) {
    if app.connect.net.is_none() {
        return;
    }
    let away = app.connect.away();
    let (pos, playing) = match app.resume_at {
        Some(at) => (at, false),
        None => (app.audio.status.position(), app.playing()),
    };
    let sig = if away { 0 } else { sig(app) };
    let mut p = Play {
        n: 0,
        playing: !away && (playing || app.buffering),
        loading: !away && app.buffering,
        pos: if away { 0 } else { pos.as_millis() as u64 },
        dur: if away { 0 } else { app.audio.status.duration().map_or(0, |d| d.as_millis() as u64) },
        vol: (app.audio.own_volume() * 100.0).round() / 100.0,
        repeat: to_net(app.queue.repeat),
        index: if away { 0 } else { part(app).1 },
        queue: None,
    };
    let told = app.connect.told.as_ref().is_some_and(|(q, s, at)| {
        *s == sig
            && (q.playing, q.loading, q.dur, q.vol, q.repeat, q.index) == (p.playing, p.loading, p.dur, p.vol, p.repeat, p.index)
            && position(q, *at).abs_diff(p.pos) < JUMP_MS
            && !(p.playing && at.elapsed() > TELL_EVERY)
    });
    if told {
        return;
    }
    app.connect.told = Some((p.clone(), sig, Instant::now()));
    // Every time, as a device that connects later is sent the last of these.
    p.queue = Some(if away { Vec::new() } else { songs(app).0 });
    if let Some(net) = &app.connect.net {
        net.publish(p, sig, app.connect.done.clone());
    }
}

// ---- Controlling

/// A device was picked: it's asked to let this one in first, if it hasn't.
pub fn pick(app: &mut App, id: &str) {
    if app.connect.is_to(id) {
        return;
    }
    if app.jam.active() {
        return app.toast(crate::tr!("connect-leave-jam"));
    }
    let Some(d) = app.connect.devices.iter().find(|d| d.id == id).cloned() else { return };
    if d.ready {
        return control(app, id);
    }
    app.connect.waiting = Some(d.id);
    app.connect.code.clear();
    if let Some(n) = &app.connect.net {
        n.pair(id);
    }
    app.toast(crate::tr!("connect-allow-there", name = d.name.as_str()));
}

/// Music playing here goes on there; otherwise what that one has is shown and steered.
fn control(app: &mut App, id: &str) {
    let playing = app.playing() || app.buffering;
    let empty = app.connect.plays.get(id).is_none_or(|(p, _)| p.queue.as_ref().is_none_or(Vec::is_empty));
    let hand_over = app.current().is_some() && (playing || empty);
    steer(app, id, hand_over);
}

fn steer(app: &mut App, id: &str, hand_over: bool) {
    let Some(to) = app.connect.net.as_ref().map(|n| n.outlet(id)) else { return };
    let playing = app.playing() || app.buffering;
    let at = app.resume_at.unwrap_or_else(|| app.audio.status.position());
    // From a third device: it stops.
    app.audio.send(AudioCmd::Pause);
    app.audio.set_away(None);
    app.note_where_left();
    app.left_from = None;
    app.clear_staged();
    app.audio.send(AudioCmd::Stop);
    app.playing_as = None;
    app.video_choice = None;
    app.connect.lost = None;
    app.connect.waiting = None;
    app.connect.to = Some(to.clone());
    app.connect.repeat = app.queue.repeat;
    app.resume_at = None;
    app.audio.set_away(Some(to));
    let volume = app.connect.plays.get(id).map(|(p, _)| p.vol);
    app.audio.show_away(at, Duration::ZERO, playing, volume);
    if hand_over {
        let (tracks, index) = songs(app);
        app.connect.synced = sig(app);
        app.connect.ask(Cmd::Repeat { mode: to_net(app.queue.repeat) });
        app.connect.ask(Cmd::Play { tracks, index, pos: at.as_millis() as u64, playing });
        app.buffering = playing;
    } else {
        show(app);
    }
    let name = app.connect.name_of(id);
    app.toast(crate::tr!("settings-playing-on", name = name.as_str()));
}

/// This computer was picked: what plays there goes on here.
pub fn here(app: &mut App) {
    if !app.connect.away() {
        return;
    }
    let playing = app.playing() || app.buffering;
    app.connect.ask(Cmd::Pause);
    stay(app, playing);
}

/// Back to playing here, from where the other device was: at once, or on the next Play.
fn stay(app: &mut App, play: bool) {
    let Some(to) = app.connect.to.take() else { return };
    let at = app.connect.plays.get(&to.to).map_or_else(|| app.audio.status.position(), |(p, at)| Duration::from_millis(position(p, *at)));
    app.audio.set_away(None);
    app.buffering = false;
    if app.current().is_none() {
        return;
    }
    if play {
        app.play_current_at(at, false);
    } else {
        hold(app, at);
    }
    app.top_up();
}

/// A song would start here: it starts there, with the queue it's in.
pub fn play_away(app: &mut App, at: Duration) {
    let (tracks, index) = songs(app);
    if tracks.is_empty() {
        return;
    }
    app.connect.synced = sig(app);
    app.connect.ask(Cmd::Play { tracks, index, pos: at.as_millis() as u64, playing: true });
    app.buffering = true;
    new_song(app);
}

/// The current song isn't the one that was: its cover, words and length.
fn new_song(app: &mut App) {
    let Some(t) = app.current().cloned() else { return };
    app.queue.started();
    app.clear_staged();
    app.playing_as = None;
    app.video_choice = None;
    app.resume_at = None;
    app.resume_as_song = false;
    app.ended = false;
    app.seek_drag = None;
    app.generation = app.alloc_generation();
    app.audio.status.wanted_gen.store(app.generation, std::sync::atomic::Ordering::Relaxed);
    app.audio.show_away(Duration::ZERO, Duration::from_secs(t.duration.unwrap_or(0) as u64), true, None);
    app.show_in_media(&t);
    if let Some(m) = &mut app.media {
        m.start(Duration::ZERO);
    }
    app.request_art();
    app.refresh_lyrics(t);
}

/// Takes over what the controlled device says it has.
fn show(app: &mut App) {
    let Some((p, _)) = app.connect.to.as_ref().and_then(|t| app.connect.plays.get(&t.to)) else { return };
    let p = p.clone();
    let before = app.current_id().map(str::to_owned);
    let queue = p.queue.unwrap_or_default();
    if queue.is_empty() {
        app.buffering = false;
        return;
    }
    let theirs = fingerprint(queue.iter().map(|t| t.id.as_str()));
    if theirs == sig(app) {
        let from = app.queue.index.unwrap_or(0) - part(app).1;
        app.queue.index = Some((from + p.index).min(app.queue.entries.len() - 1));
    } else {
        app.queue.adopt(queue, p.index, None);
        app.queue_source = None;
        app.queue_list = None;
    }
    // With explicit songs hidden here the copy lacks some: that isn't a change to send.
    app.connect.synced = sig(app);
    app.queue.repeat = from_net(p.repeat);
    app.connect.repeat = app.queue.repeat;
    if app.current_id().map(str::to_owned) != before {
        if app.sleep == Some(Sleep::SongEnd) && before.is_some() {
            app.set_sleep(None);
            app.connect.ask(Cmd::Pause);
        }
        new_song(app);
    }
    app.buffering = p.loading;
    app.audio.show_away(Duration::from_millis(p.pos), length(app, p.dur), p.playing && !p.loading, Some(p.vol));
}

fn length(app: &App, ms: u64) -> Duration {
    if ms > 0 { Duration::from_millis(ms) } else { Duration::from_secs(app.current().and_then(|t| t.duration).unwrap_or(0) as u64) }
}

/// Every frame while another device is controlled: its position moves on, and what was
/// changed here goes there.
fn follow(app: &mut App) {
    if let Some(Sleep::At(at)) = app.sleep
        && at <= Instant::now()
    {
        app.connect.ask(Cmd::Pause);
    }
    let now = sig(app);
    if now != app.connect.synced {
        app.connect.synced = now;
        let (tracks, index) = songs(app);
        app.connect.ask(Cmd::Queue { tracks, index });
    }
    if app.queue.repeat != app.connect.repeat {
        app.connect.repeat = app.queue.repeat;
        app.connect.ask(Cmd::Repeat { mode: to_net(app.queue.repeat) });
    }
    let Some((p, at, sent)) = app.connect.to.as_ref().and_then(|t| app.connect.plays.get(&t.to).map(|(p, at)| (p, *at, t.sent()))) else { return };
    // Said before it had heard the last request: not where it is now.
    if p.n < sent {
        return;
    }
    let (pos, playing) = (position(p, at), p.playing && !p.loading);
    let dur = p.dur;
    app.audio.show_away(Duration::from_millis(pos), length(app, dur), playing, None);
}

// ---- Drawing

/// The devices in "Play on". True when one was picked.
pub fn rows(app: &mut App, ui: &mut Ui) -> bool {
    if !app.connect.on {
        return false;
    }
    super::nowplaying::menu_caption(ui, crate::tr!("connect-devices"));
    let devices = app.connect.devices.clone();
    let mut picked = None;
    for d in &devices {
        let song = app.connect.plays.get(&d.id).and_then(|(p, _)| p.queue.as_ref()?.get(p.index)).map(|t| t.title.clone());
        let waiting = app.connect.waiting.as_deref() == Some(d.id.as_str());
        let note = if waiting { Some(match app.connect.code.as_str() {
            "" => crate::tr!("connect-allow-there", name = d.name.as_str()),
            code => crate::tr!("connect-code", name = d.name.as_str(), code = code),
        }) } else { song };
        if row(ui, d, note.as_deref(), app.connect.is_to(&d.id)).clicked() {
            picked = Some(d.id.clone());
        }
    }
    if devices.is_empty() {
        let font = theme::regular(13.0);
        let w = ui.available_width();
        let g = ui.painter().layout(crate::tr!("connect-none").to_owned(), font, theme::text_faint(), w - 32.0);
        let (r, _) = ui.allocate_exact_size(vec2(w, g.size().y + 12.0), Sense::hover());
        ui.painter().galley(pos2(r.left() + 16.0, r.top() + 4.0), g, theme::text_faint());
    }
    widgets::menu_divider(ui);
    if let Some(id) = &picked {
        pick(app, id);
    }
    picked.is_some()
}

fn row(ui: &mut Ui, d: &Device, note: Option<&str>, selected: bool) -> egui::Response {
    let (rect, resp) = ui.allocate_exact_size(vec2(ui.available_width(), if note.is_some() { 50.0 } else { 34.0 }), Sense::click());
    let resp = widgets::named(resp, &d.name).on_hover_cursor(egui::CursorIcon::PointingHand);
    let h = theme::anim_bool(ui.ctx(), resp.id.with("h"), resp.hovered(), 0.12);
    if h > 0.0 || selected {
        ui.painter().rect_filled(rect, theme::menu_item_radius(), theme::glass(0.05 * selected as u8 as f32 + 0.08 * h));
    }
    let (x, y) = (rect.left() + 38.0, rect.top() + 17.0);
    mark(ui, pos2(rect.left() + 20.0, y), d.kind, theme::text_dim());
    let font = if selected { theme::semibold(14.0) } else { theme::regular(14.0) };
    widgets::text_at_elided(ui, pos2(x, y - 9.0), &d.name, font, theme::text(), rect.right() - 34.0 - x);
    if selected {
        widgets::icon_at(ui, pos2(rect.right() - 16.0, y), theme::icon::CHECK, 15.0, theme::text());
    }
    if let Some(note) = note {
        widgets::text_at_elided(ui, pos2(x, y + 9.0), note, theme::regular(12.0), theme::text_dim(), rect.right() - 16.0 - x);
    }
    resp
}

/// Settings: which of the devices connected keep their liked songs and playlists the same.
pub fn sync_rows(app: &mut App, ui: &mut Ui) {
    for d in app.connect.devices.clone().into_iter().filter(|d| d.ready && app.connect.on) {
        super::pages::divider(ui);
        let mut on = d.sync;
        let label = crate::tr!("connect-sync", name = d.name.as_str());
        super::pages::setting_row(ui, &label, Some(crate::tr!("connect-sync-desc")), |ui| {
            if super::pages::toggle(ui, &mut on, &label).changed()
                && let Some(n) = &app.connect.net
            {
                n.sync(&d.id, on);
            }
        });
    }
}

/// A small phone or screen: the icon font the app carries has no phone.
fn mark(ui: &Ui, c: egui::Pos2, kind: Kind, color: egui::Color32) {
    let line = egui::Stroke::new(1.4, color);
    let p = ui.painter();
    match kind {
        Kind::Phone => {
            p.rect_stroke(Rect::from_center_size(c, vec2(9.0, 15.0)), 2.0, line, egui::StrokeKind::Middle);
            p.line_segment([c + vec2(-1.2, 4.8), c + vec2(1.2, 4.8)], line);
        }
        Kind::Pc => {
            p.rect_stroke(Rect::from_center_size(c - vec2(0.0, 1.5), vec2(15.0, 10.0)), 1.5, line, egui::StrokeKind::Middle);
            p.line_segment([c + vec2(-3.5, 6.5), c + vec2(3.5, 6.5)], line);
        }
    }
}

/// "Let this phone in?" True while it's shown.
pub fn ask_dialog(app: &mut App, ctx: &egui::Context) -> bool {
    let Some((id, name, code)) = app.connect.asking.first().cloned() else { return false };
    let modal_id = egui::Id::unique("connect-ask");
    widgets::modal_extras(ctx, modal_id);
    let modal = egui::Modal::new(modal_id).frame(notes::surface()).backdrop_color(theme::shade(0.55)).show(ctx, |ui| {
        ui.set_width(460.0_f32.min(ctx.content_rect().width() - 48.0));
        egui::Frame::new().inner_margin(egui::Margin { left: 26, right: 26, top: 24, bottom: 22 }).show(ui, |ui| {
            ui.add(egui::Label::new(egui::RichText::new(crate::tr!("connect-ask-title", name = name.as_str())).font(theme::bold(20.0)).color(theme::text())).wrap());
            ui.add_space(10.0);
            ui.add(egui::Label::new(egui::RichText::new(crate::tr!("connect-ask-body")).font(theme::regular(14.0)).color(theme::text_dim())).wrap());
            ui.add_space(16.0);
            ui.vertical_centered(|ui| ui.label(egui::RichText::new(&code).font(theme::bold(30.0)).color(theme::text())));
            ui.add_space(4.0);
            ui.add(egui::Label::new(egui::RichText::new(crate::tr!("connect-ask-code")).font(theme::regular(13.0)).color(theme::text_dim())).wrap());
            ui.add_space(8.0);
            ui.add(egui::Label::new(egui::RichText::new(crate::tr!("connect-ask-mine")).font(theme::regular(13.0)).color(theme::text_dim())).wrap());
            ui.add_space(22.0);
            // Whose it is decides whether the libraries are kept the same.
            ui.with_layout(egui::Layout::right_to_left(egui::Align::Center).with_main_wrap(true), |ui| {
                ui.spacing_mut().item_spacing = vec2(10.0, 10.0);
                let mine = widgets::pill(ui, crate::tr!("connect-mine"), None, true).clicked();
                let guest = widgets::pill(ui, crate::tr!("connect-guest"), None, false).clicked();
                let no = widgets::pill(ui, crate::tr!("connect-deny"), None, false).clicked();
                mine.then_some((true, true)).or(guest.then_some((true, false))).or(no.then_some((false, false)))
            }).inner
        }).inner
    });
    let answer = modal.inner.or(ctx.input(|i| i.key_pressed(egui::Key::Escape)).then_some((false, false)));
    if let Some((yes, sync)) = answer {
        app.connect.asking.remove(0);
        if let Some(n) = &app.connect.net {
            n.answer(&id, yes, sync);
        }
    }
    true
}

/// Dev hook: YTM_CONNECT_PICK=<secs> picks the first device then, and the computer again
/// at a second time after a comma.
pub fn dev_hooks(app: &mut App, ctx: &egui::Context, now: f64) {
    let Some(v) = dev_var("YTM_CONNECT_PICK") else { return };
    let times: Vec<f64> = v.split(',').filter_map(|t| t.parse().ok()).collect();
    let id = egui::Id::unique("dev-connect");
    let done: usize = ctx.data(|d| d.get_temp(id)).unwrap_or(0);
    let Some(&t) = times.get(done) else { return };
    if now < t || app.connect.devices.is_empty() {
        return ctx.request_repaint_after(Duration::from_secs_f64((t - now).clamp(0.05, 0.5)));
    }
    ctx.data_mut(|d| d.insert_temp(id, done + 1));
    if done.is_multiple_of(2) {
        if let Some(d) = app.connect.devices.first().map(|d| d.id.clone()) {
            pick(app, &d);
        }
    } else {
        here(app);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_position_moves_on_only_while_it_plays() {
        let ago = Instant::now() - Duration::from_secs(3);
        let p = Play { playing: true, pos: 10_000, dur: 60_000, ..Default::default() };
        assert!(position(&p, ago).abs_diff(13_000) < 200);
        assert_eq!(position(&Play { playing: false, ..p.clone() }, ago), 10_000);
        assert_eq!(position(&Play { loading: true, ..p.clone() }, ago), 10_000);
        assert_eq!(position(&Play { pos: 59_000, ..p }, ago), 60_000);
    }
}
