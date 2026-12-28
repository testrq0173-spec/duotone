//! What two devices say to each other (`connect.rs`), closed to everyone else on the
//! network.
//!
//! Each connection starts with both ends' public keys (X25519), from which each works out
//! the same secret. Every message after that is sealed with it (ChaCha20-Poly1305), under
//! a key for each direction and a count, so one can't be read, changed, repeated or left
//! out unnoticed.
//!
//! Someone in the middle could still give each end a key of their own. Devices that know
//! each other notice, as the proof of their shared key covers `bind`, which would differ.
//! For two that don't, both show `code`, and people compare it. The end that opens the
//! connection commits to a number before it sees the other's, so nobody in the middle can
//! go looking for keys that come to the same code.
//!
//! The phone's end is `lib/player/seal.dart`.

use anyhow::{Context, ensure};
use chacha20poly1305::aead::Aead;
use chacha20poly1305::{ChaCha20Poly1305, KeyInit, Nonce};
use sha2::{Digest, Sha256};
use x25519_dalek::{PublicKey, StaticSecret};

pub fn hex(b: &[u8]) -> String {
    b.iter().map(|b| format!("{b:02x}")).collect()
}

pub fn unhex(s: &str) -> Option<Vec<u8>> {
    (s.len().is_multiple_of(2) && s.is_ascii()).then(|| (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).ok()).collect())?
}

fn sha(parts: &[&[u8]]) -> [u8; 32] {
    let mut h = Sha256::new();
    parts.iter().for_each(|p| h.update(p));
    h.finalize().into()
}

/// This end's half of a new connection.
pub struct Half {
    secret: StaticSecret,
    pub number: [u8; 32],
}

impl Half {
    pub fn new() -> Self {
        let (mut secret, mut number) = ([0; 32], [0; 32]);
        getrandom::fill(&mut secret).expect("the system's random numbers");
        getrandom::fill(&mut number).expect("the system's random numbers");
        Self::from(secret, number)
    }

    fn from(secret: [u8; 32], number: [u8; 32]) -> Self {
        Self { secret: secret.into(), number }
    }

    pub fn public(&self) -> String {
        hex(PublicKey::from(&self.secret).as_bytes())
    }

    /// Settles what the number is without telling it.
    pub fn commit(&self) -> String {
        commit(&self.number)
    }

    /// `first` and `second`: the greetings as they went over the wire, the opener's first.
    pub fn join(&self, their_public: &str, first: &str, second: &str, opener: bool) -> anyhow::Result<Joined> {
        let theirs: [u8; 32] = unhex(their_public).and_then(|k| k.try_into().ok()).context("not a key")?;
        let shared = self.secret.diffie_hellman(&theirs.into());
        ensure!(shared.was_contributory(), "a key that gives nothing away");
        let said = sha(&[first.as_bytes(), &[0], second.as_bytes()]);
        let keys = hkdf::Hkdf::<Sha256>::new(Some(&said), shared.as_bytes());
        let key = |what: &str| {
            let mut k = [0; 32];
            keys.expand(what.as_bytes(), &mut k).expect("32 is a length it has");
            k
        };
        let (a, b) = (key("duotone opener"), key("duotone answerer"));
        let (ours, its) = if opener { (a, b) } else { (b, a) };
        Ok(Joined { bind: hex(&key("duotone bind")), said, out: Seal::new(ours), into: Seal::new(its) })
    }
}

pub fn commit(number: &[u8]) -> String {
    hex(&sha(&[b"duotone commit", number]))
}

pub struct Joined {
    pub bind: String,
    said: [u8; 32],
    pub out: Seal,
    pub into: Seal,
}

impl Joined {
    /// Six digits, the same at both ends unless someone is in between. `number`: the opener's.
    pub fn code(&self, number: &[u8]) -> String {
        let h = sha(&[b"duotone code", &self.said, number]);
        let n = u32::from_be_bytes([h[0], h[1], h[2], h[3]]) % 1_000_000;
        format!("{:03} {:03}", n / 1000, n % 1000)
    }
}

/// One direction of a connection.
pub struct Seal {
    key: ChaCha20Poly1305,
    count: u64,
}

impl Seal {
    fn new(key: [u8; 32]) -> Self {
        Self { key: ChaCha20Poly1305::new(&key.into()), count: 0 }
    }

    fn nonce(&mut self) -> Nonce {
        let mut n = [0; 12];
        n[4..].copy_from_slice(&self.count.to_le_bytes());
        self.count += 1;
        n.into()
    }

    pub fn close(&mut self, text: &str) -> Vec<u8> {
        let n = self.nonce();
        self.key.encrypt(&n, text.as_bytes()).expect("room for it")
    }

    pub fn open(&mut self, sealed: &[u8]) -> anyhow::Result<String> {
        let n = self.nonce();
        let text = self.key.decrypt(&n, sealed).map_err(|_| anyhow::anyhow!("not what the other end sealed"))?;
        Ok(String::from_utf8(text)?)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pair() -> (Joined, Joined, Half) {
        let (a, b) = (Half::from([1; 32], [3; 32]), Half::from([2; 32], [4; 32]));
        let (x, y) = (a.join(&b.public(), "one", "two", true).unwrap(), b.join(&a.public(), "one", "two", false).unwrap());
        (x, y, a)
    }

    #[test]
    fn both_ends_read_each_other_and_nothing_else() {
        let (mut a, mut b, half) = pair();
        assert_eq!(a.bind, b.bind);
        assert_eq!(a.code(&half.number), b.code(&half.number));
        for text in ["hello", "", "क्या"] {
            let sealed = a.out.close(text);
            assert_eq!(b.into.open(&sealed).unwrap(), text);
            // Again, it's a repeat.
            let (mut c, mut d, _) = pair();
            let one = c.out.close(text);
            assert_eq!(d.into.open(&one).unwrap(), text);
            assert!(d.into.open(&one).is_err());
        }
        let mut sealed = b.out.close("pause");
        sealed[0] ^= 1;
        assert!(a.into.open(&sealed).is_err());
    }

    /// The same numbers are in the phone's `test/seal_test.dart`.
    #[test]
    fn the_phone_comes_to_the_same() {
        let (mut a, _, half) = pair();
        let got = [half.public(), half.commit(), a.bind.clone(), a.code(&half.number), hex(&a.out.close("hello")), hex(&a.out.close("again"))];
        assert_eq!(got, SAME);
    }

    const SAME: [&str; 6] = [
        "a4e09292b651c278b9772c569f5fa9bb13d906b46ab68c9df9dc2b4409f8a209",
        "a2cd0e3b4b3932cf38c0a8aace1e2298c1a9064a0ca051ca9e558c9add84d38a",
        "c28cf83fc5b61406f6b741020719416cc7777836472ba77f05541a531203133b",
        "663 288",
        "a0e1582aff4fb6711f41b92e588a9a47f3de7a1826",
        "a58f8a8af8058751edf07a3a3265e78fa6fe757924",
    ];

    #[test]
    fn a_changed_greeting_or_an_empty_key_shows() {
        let (a, b) = (Half::new(), Half::new());
        let x = a.join(&b.public(), "one", "two", true).unwrap();
        let y = b.join(&a.public(), "one", "2", false).unwrap();
        assert_ne!(x.bind, y.bind);
        assert!(a.join(&"00".repeat(32), "one", "two", true).is_err());
        assert!(a.join("zz", "one", "two", true).is_err());
    }
}
