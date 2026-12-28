//! Duotone on the same network: phones and computers that find each other and control
//! each other's music.
//!
//! Everyone says they're here by UDP broadcast every few seconds, and answers those who
//! do. Two devices share one WebSocket, whichever of them opened it, so a firewall that
//! lets nothing in on one side doesn't matter. Over it each tells what it plays, and does
//! what the other asks.
//!
//! A device has to be let in once, by someone at the other one. From then on both hold a
//! key, and each proves it has it over a number the other makes up (HMAC), so the key
//! isn't sent again.
//!
//! The network runs on a thread of its own. The UI talks to it through channels and is
//! woken when something arrives. The phone's end is `lib/player/connect.dart`.

use std::collections::HashMap;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

use crossbeam_channel::{Receiver, Sender, unbounded};
use futures_util::{SinkExt, StreamExt};
use hmac::{Hmac, Mac};
use serde::{Deserialize, Serialize};
use tokio::net::{TcpListener, TcpStream, UdpSocket};
use tokio::sync::{mpsc, oneshot};
use tokio_tungstenite::WebSocketStream;
use tokio_tungstenite::tungstenite::Message;
use tokio_tungstenite::tungstenite::protocol::WebSocketConfig;

use crate::model::Track;

/// Where devices say they're here (UDP). A second copy on one computer takes any port.
const FIND_PORT: u16 = 26542;
/// Where they connect (TCP), if it's free: a fixed one can be let through a firewall.
const LINK_PORT: u16 = 26543;
const ANNOUNCE_EVERY: Duration = Duration::from_secs(5);
/// A device not heard of for this long is gone.
const GONE_AFTER: Duration = Duration::from_secs(20);
/// A link nothing came over for this long is dead (each end pings every `ANNOUNCE_EVERY`).
const SILENT_AFTER: Duration = Duration::from_secs(16);
const DIAL_AGAIN: Duration = Duration::from_secs(6);
/// A device that isn't let in and asks for nothing is let go of.
const STRANGER_STAYS: Duration = Duration::from_secs(90);
const MAX_LINKS: usize = 16;
const MAX_MESSAGE: usize = 4 << 20;
/// Songs of a queue sent at most, and how many of them from before the one playing.
pub const QUEUE_MAX: usize = 500;
pub const QUEUE_BEFORE: usize = 50;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    #[default]
    Pc,
    Phone,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Repeat {
    #[default]
    Off,
    All,
    One,
}

/// A device on the network. `ready`: let in, and connected.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Device {
    pub id: String,
    pub name: String,
    pub kind: Kind,
    pub ready: bool,
}

/// What a device plays.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
pub struct Play {
    /// The last request of the receiver's that this already allows for.
    #[serde(default)]
    pub n: u64,
    pub playing: bool,
    #[serde(default)]
    pub loading: bool,
    /// ms
    pub pos: u64,
    #[serde(default)]
    pub dur: u64,
    /// 0 to 1
    pub vol: f32,
    pub repeat: Repeat,
    pub index: usize,
    /// Only when it isn't the one sent before.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub queue: Option<Vec<Track>>,
}

/// What one device asks of another.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(tag = "k", rename_all = "lowercase")]
pub enum Cmd {
    /// Play this queue, from `pos` ms into its song `index`.
    Play { tracks: Vec<Track>, index: usize, pos: u64, playing: bool },
    /// The queue changed around the song playing.
    Queue { tracks: Vec<Track>, index: usize },
    Pause,
    Resume,
    Seek { pos: u64 },
    Next,
    Prev,
    Volume { v: f32 },
    Repeat { mode: Repeat },
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(tag = "t", rename_all = "lowercase")]
enum Msg {
    Hello { v: u32, id: String, name: String, kind: Kind, nonce: String },
    /// Proof of holding the key; none without one.
    Auth { mac: Option<String> },
    /// Asks to be let in.
    Pair,
    Paired { key: String },
    Denied,
    State(Play),
    Cmd {
        n: u64,
        #[serde(flatten)]
        cmd: Cmd,
    },
    Ping,
}

/// The UDP datagram. `call` names the device the sender would like a connection from.
#[derive(Debug, Serialize, Deserialize)]
struct Here {
    duotone: u32,
    id: String,
    name: String,
    kind: Kind,
    port: u16,
    #[serde(default)]
    re: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    call: Option<String>,
}

#[derive(Debug)]
pub enum Event {
    Devices(Vec<Device>),
    /// `name` asks to be let in: `To::Answer` it.
    Ask { id: String, name: String },
    /// Let in, and connected.
    Ready(String),
    Denied(String),
    /// Its queue is always there, whether it came with this or before.
    State(String, Play),
    Cmd { from: String, n: u64, cmd: Cmd },
    Lost(String),
}

enum To {
    Pair(String),
    Answer(String, bool),
    /// What this device plays, its queue's fingerprint, and the last request done for each.
    Publish(Play, u64, HashMap<String, u64>),
    Cmd { to: String, n: u64, cmd: Cmd },
}

/// Where requests to one device go. Numbered, so its answers can be told from what it said
/// before it had heard them.
#[derive(Clone)]
pub struct Outlet {
    pub to: String,
    tx: mpsc::UnboundedSender<To>,
    n: Arc<AtomicU64>,
    last: Arc<AtomicU64>,
}

impl Outlet {
    pub fn send(&self, cmd: Cmd) {
        let n = self.n.fetch_add(1, Ordering::Relaxed) + 1;
        self.last.store(n, Ordering::Relaxed);
        let _ = self.tx.send(To::Cmd { to: self.to.clone(), n, cmd });
    }

    /// The last request sent this way; 0 before the first, when all it says is news.
    pub fn sent(&self) -> u64 {
        self.last.load(Ordering::Relaxed)
    }
}

pub struct Connect {
    tx: mpsc::UnboundedSender<To>,
    events: Receiver<Event>,
    n: Arc<AtomicU64>,
    /// Dropping it ends the thread.
    _stop: oneshot::Sender<()>,
}

impl Connect {
    pub fn start(data_dir: &Path, name: String, wake: impl Fn() + Send + Sync + 'static) -> anyhow::Result<Self> {
        Self::start_on(data_dir, name, Kind::Pc, FIND_PORT, LINK_PORT, wake)
    }

    fn start_on(data_dir: &Path, name: String, kind: Kind, find: u16, link: u16, wake: impl Fn() + Send + Sync + 'static) -> anyhow::Result<Self> {
        let (tx, rx) = mpsc::unbounded_channel();
        let (ev_tx, events) = unbounded();
        let (stop, stopped) = oneshot::channel();
        let book = Book::load(data_dir.join("connect.json"));
        std::thread::Builder::new().name("connect".into()).spawn(move || {
            let rt = match tokio::runtime::Builder::new_current_thread().enable_all().build() {
                Ok(rt) => rt,
                Err(e) => return log::warn!("connect: {e}"),
            };
            rt.block_on(async {
                let net = Net::new(book, name, kind, find, link, ev_tx, Arc::new(wake)).await;
                match net {
                    Ok(net) => tokio::select! {
                        _ = net.run(rx) => {}
                        _ = stopped => {}
                    },
                    Err(e) => log::warn!("connect: {e:#}"),
                }
            });
        })?;
        // The time, so requests go on counting up after a restart the others didn't notice.
        let n = Arc::new(AtomicU64::new(crate::unix_secs() * 1000));
        Ok(Self { tx, events, n, _stop: stop })
    }

    pub fn try_recv(&self) -> Option<Event> {
        self.events.try_recv().ok()
    }

    pub fn outlet(&self, to: &str) -> Outlet {
        Outlet { to: to.to_owned(), tx: self.tx.clone(), n: self.n.clone(), last: Arc::default() }
    }

    /// Ask to be let in.
    pub fn pair(&self, id: &str) {
        let _ = self.tx.send(To::Pair(id.to_owned()));
    }

    pub fn answer(&self, id: &str, yes: bool) {
        let _ = self.tx.send(To::Answer(id.to_owned(), yes));
    }

    pub fn publish(&self, play: Play, queue: u64, done: HashMap<String, u64>) {
        let _ = self.tx.send(To::Publish(play, queue, done));
    }
}

/// Who this device is, and the keys of those it let in or was let in by.
#[derive(Default, Serialize, Deserialize)]
struct Book {
    id: String,
    #[serde(default)]
    keys: HashMap<String, String>,
    #[serde(skip)]
    file: PathBuf,
}

impl Book {
    fn load(file: PathBuf) -> Self {
        let mut book: Self = std::fs::read(&file).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        book.file = file;
        if book.id.is_empty() {
            book.id = random(8);
            book.save();
        }
        book
    }

    fn save(&self) {
        let written = serde_json::to_vec(self).map_err(std::io::Error::from).and_then(|b| std::fs::write(&self.file, b));
        if let Err(e) = written {
            log::warn!("connect: saving {}: {e}", self.file.display());
        }
    }
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|b| format!("{b:02x}")).collect()
}

fn random(bytes: usize) -> String {
    let mut b = vec![0u8; bytes];
    getrandom::fill(&mut b).expect("the system's random numbers");
    hex(&b)
}

/// Proof that `id` holds `key`, for whoever made up `nonce`.
fn proof(key: &str, id: &str, nonce: &str) -> Hmac<sha2::Sha256> {
    let mut mac = Hmac::<sha2::Sha256>::new_from_slice(key.as_bytes()).expect("any length");
    mac.update(format!("duotone:{id}:{nonce}").as_bytes());
    mac
}

fn unhex(s: &str) -> Option<Vec<u8>> {
    (s.len().is_multiple_of(2) && s.is_ascii()).then(|| (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).ok()).collect())?
}

/// Another device could send anything: only songs a jam's guest could be sent.
fn clean(tracks: Vec<Track>, index: usize) -> (Vec<Track>, usize) {
    let mut at = 0;
    let mut kept = Vec::new();
    for (i, t) in tracks.into_iter().take(QUEUE_MAX).enumerate() {
        if let Some(t) = crate::jam::peer_track(t) {
            if i <= index {
                at = kept.len();
            }
            kept.push(t);
        }
    }
    (kept, at)
}

fn clean_cmd(cmd: Cmd) -> Option<Cmd> {
    Some(match cmd {
        Cmd::Play { tracks, index, pos, playing } => {
            let (tracks, index) = clean(tracks, index);
            if tracks.is_empty() {
                return None;
            }
            Cmd::Play { tracks, index, pos, playing }
        }
        Cmd::Queue { tracks, index } => {
            let (tracks, index) = clean(tracks, index);
            Cmd::Queue { tracks, index }
        }
        Cmd::Volume { v } if !v.is_finite() => return None,
        Cmd::Volume { v } => Cmd::Volume { v: v.clamp(0.0, 1.0) },
        cmd => cmd,
    })
}

struct Seen {
    name: String,
    kind: Kind,
    addr: SocketAddr,
    first: Instant,
    last: Instant,
    dialed: Option<Instant>,
}

/// What a link's own task tells the loop.
enum Wire {
    Open(u64, mpsc::UnboundedSender<String>, bool),
    Got(u64, Box<Msg>),
    Closed(u64),
}

struct Link {
    out: mpsc::UnboundedSender<String>,
    /// This end opened it.
    ours: bool,
    /// What this end made up for the other to prove its key over.
    nonce: String,
    peer: Option<(String, String, Kind)>,
    ready: bool,
    asked: bool,
    asks: bool,
    opened: Instant,
    heard: Instant,
    /// The fingerprint of the queue sent last.
    queue: Option<u64>,
    /// Its queue, as sent last.
    its_queue: Vec<Track>,
}

impl Link {
    fn send(&self, m: &Msg) {
        if let Ok(s) = serde_json::to_string(m) {
            let _ = self.out.send(s);
        }
    }

    fn is(&self, id: &str) -> bool {
        self.peer.as_ref().is_some_and(|p| p.0 == id)
    }
}

struct Net {
    book: Book,
    name: String,
    kind: Kind,
    find: u16,
    events: Sender<Event>,
    wake: Arc<dyn Fn() + Send + Sync>,
    udp: UdpSocket,
    tcp: TcpListener,
    port: u16,
    wire: mpsc::UnboundedSender<Wire>,
    wires: Option<mpsc::UnboundedReceiver<Wire>>,
    next_link: u64,
    links: HashMap<u64, Link>,
    seen: HashMap<String, Seen>,
    /// A device picked here that hasn't let this one in yet.
    wanted: Option<(String, Instant)>,
    told: Vec<Device>,
    play: Option<(Play, u64, HashMap<String, u64>)>,
}

impl Net {
    async fn new(book: Book, name: String, kind: Kind, find: u16, link: u16, events: Sender<Event>, wake: Arc<dyn Fn() + Send + Sync>) -> anyhow::Result<Self> {
        let any = |p| SocketAddr::from((Ipv4Addr::UNSPECIFIED, p));
        let udp = match UdpSocket::bind(any(find)).await {
            Ok(s) => s,
            Err(_) => UdpSocket::bind(any(0)).await?,
        };
        udp.set_broadcast(true)?;
        let tcp = match TcpListener::bind(any(link)).await {
            Ok(s) => s,
            Err(_) => TcpListener::bind(any(0)).await?,
        };
        let port = tcp.local_addr()?.port();
        log::info!("connect: \"{name}\" ({}) on port {port}", book.id);
        let (wire, wires) = mpsc::unbounded_channel();
        Ok(Self { book, name, kind, find, events, wake, udp, tcp, port, wire, wires: Some(wires), next_link: 0, links: HashMap::new(), seen: HashMap::new(), wanted: None, told: Vec::new(), play: None })
    }

    async fn run(mut self, mut ui: mpsc::UnboundedReceiver<To>) {
        let mut wires = self.wires.take().expect("run once");
        let mut tick = tokio::time::interval(Duration::from_secs(1));
        tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        let mut announced: Option<Instant> = None;
        let mut buf = vec![0u8; 2048];
        loop {
            tokio::select! {
                got = self.udp.recv_from(&mut buf) => match got {
                    Ok((n, from)) => {
                        if let Ok(here) = serde_json::from_slice::<Here>(&buf[..n]) {
                            self.here(here, from).await;
                        }
                    }
                    // Windows says here that an earlier datagram found no one.
                    Err(_) => tokio::time::sleep(Duration::from_millis(20)).await,
                },
                got = self.tcp.accept() => match got {
                    Ok((stream, _)) if self.links.len() < MAX_LINKS => self.link(Some(stream), None),
                    Ok(_) => {}
                    Err(_) => tokio::time::sleep(Duration::from_millis(100)).await,
                },
                Some(w) = wires.recv() => self.wire(w),
                to = ui.recv() => match to {
                    Some(to) => self.ui(to),
                    None => return,
                },
                _ = tick.tick() => {
                    if announced.is_none_or(|t| t.elapsed() >= ANNOUNCE_EVERY) {
                        announced = Some(Instant::now());
                        self.announce().await;
                        for l in self.links.values() {
                            l.send(&Msg::Ping);
                        }
                    }
                    self.tidy();
                    self.dial();
                }
            }
            self.tell_devices();
        }
    }

    fn emit(&self, e: Event) {
        let _ = self.events.send(e);
        (self.wake)();
    }

    fn me(&self, re: bool) -> Vec<u8> {
        let call = self.wanted.as_ref().map(|w| w.0.clone());
        serde_json::to_vec(&Here { duotone: 1, id: self.book.id.clone(), name: self.name.clone(), kind: self.kind, port: self.port, re, call }).unwrap_or_default()
    }

    /// Every network this device is on, and this computer itself (another copy, or a test).
    async fn announce(&self) {
        let mut to: Vec<Ipv4Addr> = vec![Ipv4Addr::LOCALHOST];
        for i in if_addrs::get_if_addrs().unwrap_or_default() {
            if let if_addrs::IfAddr::V4(a) = i.addr
                && !a.ip.is_loopback()
                && let Some(all) = a.broadcast
            {
                to.push(all);
            }
        }
        let me = self.me(false);
        for ip in to {
            let _ = self.udp.send_to(&me, (ip, self.find)).await;
        }
    }

    async fn here(&mut self, h: Here, from: SocketAddr) {
        if h.duotone != 1 || h.id == self.book.id || h.id.is_empty() || h.id.len() > 64 {
            return;
        }
        if !h.re {
            let _ = self.udp.send_to(&self.me(true), from).await;
        }
        let now = Instant::now();
        let addr = SocketAddr::new(from.ip(), h.port);
        let name: String = h.name.chars().filter(|c| !c.is_control()).take(60).collect();
        let called = h.call.as_deref() == Some(self.book.id.as_str());
        let s = self.seen.entry(h.id.clone()).or_insert(Seen { name: String::new(), kind: h.kind, addr, first: now, last: now, dialed: None });
        // One heard over the network and from this computer itself keeps its first address.
        if s.addr.port() != addr.port() || s.addr.ip().is_loopback() == addr.ip().is_loopback() || s.last.elapsed() > GONE_AFTER {
            s.addr = addr;
        }
        (s.name, s.kind, s.last) = (name, h.kind, now);
        if called && !self.links.values().any(|l| l.is(&h.id)) {
            self.dial_to(&h.id);
        }
    }

    fn linked(&self, id: &str) -> bool {
        self.links.values().any(|l| l.is(id))
    }

    /// Connects to those let in, and to one picked. Of two that both would, the one with
    /// the lower id goes first, and the other steps in when nothing came of it.
    fn dial(&mut self) {
        let due: Vec<String> = self.seen.iter().filter(|(id, s)| {
            let wanted = self.wanted.as_ref().is_some_and(|w| w.0 == **id);
            let known = self.book.keys.contains_key(*id);
            (wanted || known && (self.book.id < **id || s.first.elapsed() > Duration::from_secs(4))) && !self.linked(id)
        }).map(|(id, _)| id.clone()).collect();
        for id in due {
            self.dial_to(&id);
        }
    }

    fn dial_to(&mut self, id: &str) {
        let Some(s) = self.seen.get_mut(id) else { return };
        if s.dialed.is_some_and(|t| t.elapsed() < DIAL_AGAIN) || self.links.len() >= MAX_LINKS {
            return;
        }
        s.dialed = Some(Instant::now());
        let addr = s.addr;
        self.link(None, Some(addr));
    }

    /// One side of a connection, on a task of its own: taken (`stream`) or opened (`to`).
    fn link(&mut self, stream: Option<TcpStream>, to: Option<SocketAddr>) {
        self.next_link += 1;
        let (no, wire) = (self.next_link, self.wire.clone());
        tokio::spawn(async move {
            let config = WebSocketConfig::default().max_message_size(Some(MAX_MESSAGE)).max_frame_size(Some(MAX_MESSAGE));
            let opening = async {
                match (stream, to) {
                    (Some(s), _) => {
                        let _ = s.set_nodelay(true);
                        tokio_tungstenite::accept_hdr_async_with_config(s, crate::remote::reject_browser_origin, Some(config)).await.map(Either::In)
                    }
                    (None, Some(to)) => {
                        let host = match to.ip() {
                            IpAddr::V4(ip) => ip.to_string(),
                            IpAddr::V6(ip) => format!("[{ip}]"),
                        };
                        tokio_tungstenite::connect_async_with_config(format!("ws://{host}:{}/", to.port()), Some(config), true).await.map(|(s, _)| Either::Out(s))
                    }
                    (None, None) => unreachable!("one or the other"),
                }
            };
            match tokio::time::timeout(Duration::from_secs(5), opening).await {
                Ok(Ok(Either::In(s))) => carry(s, no, false, wire).await,
                Ok(Ok(Either::Out(s))) => carry(s, no, true, wire).await,
                Ok(Err(e)) => log::debug!("connect: {to:?}: {e}"),
                Err(_) => log::debug!("connect: {to:?}: no answer"),
            }
        });
    }

    fn wire(&mut self, w: Wire) {
        match w {
            Wire::Open(no, out, ours) => {
                let now = Instant::now();
                let l = Link { out, ours, nonce: random(16), peer: None, ready: false, asked: false, asks: false, opened: now, heard: now, queue: None, its_queue: Vec::new() };
                l.send(&Msg::Hello { v: 1, id: self.book.id.clone(), name: self.name.clone(), kind: self.kind, nonce: l.nonce.clone() });
                self.links.insert(no, l);
            }
            Wire::Closed(no) => self.close(no),
            Wire::Got(no, msg) => self.got(no, *msg),
        }
    }

    fn close(&mut self, no: u64) {
        let Some(l) = self.links.remove(&no) else { return };
        if l.ready
            && let Some((id, ..)) = l.peer
            && !self.links.values().any(|o| o.ready && o.is(&id))
        {
            log::info!("connect: lost {id}");
            self.emit(Event::Lost(id));
        }
    }

    fn got(&mut self, no: u64, msg: Msg) {
        let Some(l) = self.links.get_mut(&no) else { return };
        l.heard = Instant::now();
        match msg {
            Msg::Hello { v: 1, id, name, kind, nonce } if l.peer.is_none() && id != self.book.id && !id.is_empty() && id.len() <= 64 => {
                let mac = self.book.keys.get(&id).map(|k| hex(&proof(k, &self.book.id, &nonce).finalize().into_bytes()));
                l.send(&Msg::Auth { mac });
                let name: String = name.chars().filter(|c| !c.is_control()).take(60).collect();
                l.peer = Some((id.clone(), name, kind));
                let ours = l.ours;
                // Both opened one at once: both keep the one from the lower id. Otherwise
                // the newer is the live one.
                let lower = if ours { self.book.id < id } else { id < self.book.id };
                let other = self.links.iter().find(|(o, l)| **o != no && l.is(&id)).map(|(o, l)| (*o, l.opened.elapsed() < Duration::from_secs(5) && l.ours != ours));
                if let Some((old, at_once)) = other {
                    if at_once && !lower {
                        self.links.remove(&no);
                        return;
                    }
                    // One in use stays until the new one has proved who it is.
                    if !self.links[&old].ready {
                        self.links.remove(&old);
                    }
                }
                if self.wanted.as_ref().is_some_and(|w| w.0 == id) && !self.book.keys.contains_key(&id) {
                    self.ask(no);
                }
            }
            Msg::Auth { mac } => {
                let Some((id, ..)) = l.peer.clone() else { return };
                let good = |k: &String| mac.as_deref().and_then(unhex).is_some_and(|m| proof(k, &id, &l.nonce).verify_slice(&m).is_ok());
                if self.book.keys.get(&id).is_some_and(good) {
                    self.ready(no);
                } else if self.wanted.as_ref().is_some_and(|w| w.0 == id) {
                    // Its side has forgotten this one: ask again.
                    self.ask(no);
                }
            }
            Msg::Pair if !l.asks => {
                let Some((id, name, _)) = l.peer.clone() else { return };
                l.asks = true;
                self.emit(Event::Ask { id, name });
            }
            Msg::Paired { key } if l.asked && key.len() >= 32 => {
                let Some((id, ..)) = l.peer.clone() else { return };
                self.book.keys.insert(id, key);
                self.book.save();
                self.ready(no);
            }
            Msg::Denied if l.asked => {
                l.asked = false;
                let Some((id, ..)) = l.peer.clone() else { return };
                self.wanted = None;
                self.emit(Event::Denied(id));
            }
            Msg::State(mut p) if l.ready => {
                if let Some(q) = p.queue.take() {
                    let (q, index) = clean(q, p.index);
                    l.its_queue = q;
                    p.index = index;
                }
                p.queue = Some(l.its_queue.clone());
                p.vol = if p.vol.is_finite() { p.vol.clamp(0.0, 1.0) } else { 1.0 };
                let Some((id, ..)) = l.peer.clone() else { return };
                self.emit(Event::State(id, p));
            }
            Msg::Cmd { n, cmd } if l.ready => {
                let Some((from, ..)) = l.peer.clone() else { return };
                if let Some(cmd) = clean_cmd(cmd) {
                    self.emit(Event::Cmd { from, n, cmd });
                }
            }
            _ => {}
        }
    }

    fn ask(&mut self, no: u64) {
        let Some(l) = self.links.get_mut(&no).filter(|l| !l.asked && !l.ready) else { return };
        l.asked = true;
        l.send(&Msg::Pair);
    }

    fn ready(&mut self, no: u64) {
        let Some(l) = self.links.get_mut(&no).filter(|l| !l.ready) else { return };
        l.ready = true;
        l.queue = None;
        let Some((id, name, _)) = l.peer.clone() else { return };
        log::info!("connect: \"{name}\" ({id})");
        self.links.retain(|o, l| *o == no || !l.is(&id));
        if self.wanted.as_ref().is_some_and(|w| w.0 == id) {
            self.wanted = None;
        }
        self.tell_devices();
        self.emit(Event::Ready(id));
        self.tell(no);
    }

    /// What this device plays, to link `no`.
    fn tell(&mut self, no: u64) {
        let (Some((play, sig, done)), Some(l)) = (&self.play, self.links.get_mut(&no).filter(|l| l.ready)) else { return };
        let mut p = play.clone();
        p.n = l.peer.as_ref().and_then(|p| done.get(&p.0)).copied().unwrap_or(0);
        if l.queue == Some(*sig) {
            p.queue = None;
        }
        l.queue = Some(*sig);
        l.send(&Msg::State(p));
    }

    fn ui(&mut self, to: To) {
        match to {
            To::Pair(id) => {
                self.wanted = Some((id.clone(), Instant::now()));
                if let Some(no) = self.links.iter().find(|(_, l)| l.is(&id)).map(|(no, _)| *no) {
                    self.ask(no);
                } else if let Some(s) = self.seen.get_mut(&id) {
                    s.dialed = None;
                    self.dial_to(&id);
                }
            }
            To::Answer(id, yes) => {
                let Some((no, l)) = self.links.iter_mut().find(|(_, l)| l.asks && l.is(&id)) else { return };
                l.asks = false;
                if !yes {
                    return l.send(&Msg::Denied);
                }
                let no = *no;
                let key = random(32);
                l.send(&Msg::Paired { key: key.clone() });
                self.book.keys.insert(id, key);
                self.book.save();
                self.ready(no);
            }
            To::Publish(play, sig, done) => {
                self.play = Some((play, sig, done));
                let all: Vec<u64> = self.links.keys().copied().collect();
                for no in all {
                    self.tell(no);
                }
            }
            To::Cmd { to, n, cmd } => {
                if let Some(l) = self.links.values().find(|l| l.ready && l.is(&to)) {
                    l.send(&Msg::Cmd { n, cmd });
                }
            }
        }
    }

    fn tidy(&mut self) {
        let dead: Vec<u64> = self.links.iter().filter(|(_, l)| {
            l.heard.elapsed() > SILENT_AFTER || (!l.ready && l.opened.elapsed() > STRANGER_STAYS)
        }).map(|(no, _)| *no).collect();
        for no in dead {
            self.close(no);
        }
        self.wanted.take_if(|w| w.1.elapsed() > STRANGER_STAYS);
        let links = &self.links;
        self.seen.retain(|id, s| s.last.elapsed() < GONE_AFTER || links.values().any(|l| l.is(id)));
    }

    fn tell_devices(&mut self) {
        let mut all: Vec<Device> = self.seen.iter().map(|(id, s)| Device { id: id.clone(), name: s.name.clone(), kind: s.kind, ready: false }).collect();
        for l in self.links.values() {
            let Some((id, name, kind)) = &l.peer else { continue };
            match all.iter_mut().find(|d| d.id == *id) {
                Some(d) => d.ready |= l.ready,
                None => all.push(Device { id: id.clone(), name: name.clone(), kind: *kind, ready: l.ready }),
            }
        }
        all.sort_by(|a, b| (a.name.to_lowercase(), &a.id).cmp(&(b.name.to_lowercase(), &b.id)));
        if all != self.told {
            self.told = all.clone();
            self.emit(Event::Devices(all));
        }
    }
}

enum Either<A, B> {
    In(A),
    Out(B),
}

/// Passes messages between a connection and the loop until either lets go.
async fn carry<S: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin>(ws: WebSocketStream<S>, no: u64, ours: bool, wire: mpsc::UnboundedSender<Wire>) {
    let (out, mut queued) = mpsc::unbounded_channel::<String>();
    let (mut write, mut read) = ws.split();
    let _ = wire.send(Wire::Open(no, out, ours));
    loop {
        tokio::select! {
            text = queued.recv() => match text {
                Some(t) => if write.send(Message::text(t)).await.is_err() { break },
                None => {
                    let _ = write.close().await;
                    break;
                }
            },
            got = read.next() => match got {
                Some(Ok(Message::Text(t))) => match serde_json::from_str::<Msg>(&t) {
                    Ok(m) => { let _ = wire.send(Wire::Got(no, Box::new(m))); }
                    // Something a newer version says.
                    Err(e) => log::debug!("connect: {e}"),
                },
                Some(Ok(Message::Close(_)) | Err(_)) | None => break,
                Some(Ok(_)) => {}
            },
        }
    }
    let _ = wire.send(Wire::Closed(no));
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Dev {
        net: Connect,
        dir: PathBuf,
        past: Vec<Event>,
    }

    impl Dev {
        fn new(name: &str, port: u16) -> Self {
            let dir = std::env::temp_dir().join(format!("duotone-connect-{}-{name}-{port}", std::process::id()));
            std::fs::create_dir_all(&dir).unwrap();
            let net = Connect::start_on(&dir, name.into(), Kind::Pc, port, 0, || {}).unwrap();
            Self { net, dir, past: Vec::new() }
        }

        fn id(&self) -> String {
            let end = Instant::now() + Duration::from_secs(5);
            loop {
                let book = Book::load(self.dir.join("connect.json"));
                if !book.id.is_empty() {
                    return book.id;
                }
                assert!(Instant::now() < end);
            }
        }

        /// The first event `f` takes, within a while.
        fn wait<T>(&mut self, what: &str, f: impl Fn(&Event) -> Option<T>) -> T {
            let end = Instant::now() + Duration::from_secs(12);
            while Instant::now() < end {
                if let Ok(e) = self.net.events.recv_timeout(Duration::from_millis(50)) {
                    let got = f(&e);
                    self.past.push(e);
                    if let Some(got) = got {
                        return got;
                    }
                }
            }
            panic!("never: {what}; {:?}", self.past);
        }
    }

    impl Drop for Dev {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.dir);
        }
    }

    fn track(id: &str) -> Track {
        Track { id: id.into(), title: id.into(), ..Default::default() }
    }

    fn sees(d: &mut Dev, id: &str) {
        d.wait("found", |e| matches!(e, Event::Devices(all) if all.iter().any(|d| d.id == id)).then_some(()));
    }

    #[test]
    fn devices_find_each_other_and_talk_once_let_in() {
        let (mut a, mut b) = (Dev::new("a", 26581), Dev::new("b", 26581));
        let (ia, ib) = (a.id(), b.id());
        assert_ne!(ia, ib);
        let play = Play { playing: true, pos: 5000, vol: 0.5, index: 1, queue: Some(vec![track("aaaaaaaaaaa"), track("bbbbbbbbbbb")]), ..Default::default() };
        b.net.publish(play.clone(), 7, HashMap::new());
        sees(&mut a, &ib);

        a.net.pair(&ib);
        assert_eq!(b.wait("asked", |e| if let Event::Ask { id, .. } = e { Some(id.clone()) } else { None }), ia);
        b.net.answer(&ia, false);
        a.wait("denied", |e| matches!(e, Event::Denied(_)).then_some(()));
        // Not let in: nothing was told, and nothing it asks is done.
        assert!(!a.past.iter().any(|e| matches!(e, Event::State(..) | Event::Ready(_))));
        a.net.outlet(&ib).send(Cmd::Next);

        a.net.pair(&ib);
        b.wait("asked again", |e| matches!(e, Event::Ask { .. }).then_some(()));
        b.net.answer(&ia, true);
        a.wait("ready", |e| matches!(e, Event::Ready(id) if *id == ib).then_some(()));
        let told = a.wait("told", |e| if let Event::State(_, p) = e { Some(p.clone()) } else { None });
        assert_eq!((told.pos, told.index, told.queue.unwrap().len()), (5000, 1, 2));
        assert!(!b.past.iter().any(|e| matches!(e, Event::Cmd { .. })));

        let out = a.net.outlet(&ib);
        // Before anything is asked, what it says is already news.
        assert!(told.n >= out.sent());
        out.send(Cmd::Seek { pos: 42 });
        let (n, cmd) = b.wait("a request", |e| if let Event::Cmd { n, cmd, .. } = e { Some((*n, cmd.clone())) } else { None });
        assert_eq!((n, cmd), (out.sent(), Cmd::Seek { pos: 42 }));
        // Without the queue, as it's the same: it's still there, and the request is answered.
        b.net.publish(Play { pos: 42, queue: play.queue.clone(), ..play }, 7, HashMap::from([(ia.clone(), n)]));
        let told = a.wait("told again", |e| if let Event::State(_, p) = e { Some(p.clone()) } else { None });
        assert_eq!((told.n, told.pos, told.queue.unwrap().len()), (n, 42, 2));

        // The key is kept: back after a restart, it's let in without asking.
        let dir = b.dir.clone();
        let kept = std::fs::read(dir.join("connect.json")).unwrap();
        drop(b);
        a.wait("lost", |e| matches!(e, Event::Lost(_)).then_some(()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("connect.json"), kept).unwrap();
        let b = Dev::new("b", 26581);
        a.wait("ready again", |e| matches!(e, Event::Ready(id) if *id == ib).then_some(()));
        drop(b);
    }

    #[test]
    fn a_wrong_key_opens_nothing() {
        let port = 26582;
        let dir = |n: &str| std::env::temp_dir().join(format!("duotone-connect-{}-{n}-{port}", std::process::id()));
        for (n, id, other, key) in [("c", "c0", "d0", "1".repeat(64)), ("d", "d0", "c0", "2".repeat(64))] {
            std::fs::create_dir_all(dir(n)).unwrap();
            std::fs::write(dir(n).join("connect.json"), serde_json::json!({ "id": id, "keys": { other: key } }).to_string()).unwrap();
        }
        let (mut c, d) = (Dev::new("c", port), Dev::new("d", port));
        c.net.publish(Play::default(), 1, HashMap::new());
        d.net.publish(Play::default(), 1, HashMap::new());
        sees(&mut c, "d0");
        std::thread::sleep(Duration::from_secs(3));
        let mut all = std::mem::take(&mut c.past);
        all.extend(c.net.events.try_iter());
        all.extend(d.net.events.try_iter());
        assert!(!all.iter().any(|e| matches!(e, Event::Ready(_) | Event::State(..) | Event::Ask { .. })), "{all:?}");
    }

    #[test]
    fn songs_from_another_device_are_checked() {
        let (kept, at) = clean(vec![track("../../../../x"), track("aaaaaaaaaaa"), track("bbbbbbbbbbb")], 2);
        assert_eq!((kept.len(), at), (2, 1));
        assert_eq!(clean_cmd(Cmd::Volume { v: 7.0 }), Some(Cmd::Volume { v: 1.0 }));
        assert_eq!(clean_cmd(Cmd::Volume { v: f32::NAN }), None);
        assert_eq!(clean_cmd(Cmd::Play { tracks: vec![track("no")], index: 0, pos: 0, playing: true }), None);
    }

    #[test]
    fn messages_read_as_the_phone_writes_them() {
        let m: Msg = serde_json::from_str(r#"{"t":"cmd","n":3,"k":"repeat","mode":"one"}"#).unwrap();
        assert!(matches!(m, Msg::Cmd { n: 3, cmd: Cmd::Repeat { mode: Repeat::One } }));
        let m: Msg = serde_json::from_str(r#"{"t":"state","n":0,"playing":true,"loading":false,"dur":200000,"vol":1,"repeat":"off","index":0,"pos":12}"#).unwrap();
        assert!(matches!(m, Msg::State(Play { pos: 12, queue: None, .. })));
    }
}
