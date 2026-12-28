import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

/// What two devices say to each other, closed to everyone else on the network. How, and
/// why this way, is in `src/seal.rs` of the PC app, which this has to agree with.

String hex(List<int> b) => [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();

Uint8List unhex(String s) {
  if (s.length.isOdd || !RegExp(r'^[0-9a-f]*$').hasMatch(s)) throw const FormatException('not hex');
  return Uint8List.fromList([
    for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16),
  ]);
}

Uint8List randomBytes(int n) {
  final r = Random.secure();
  return Uint8List.fromList([for (var i = 0; i < n; i++) r.nextInt(256)]);
}

List<int> _sha(List<List<int>> parts) => c.sha256.convert([for (final p in parts) ...p]).bytes;

String commit(List<int> number) => hex(_sha([utf8.encode('duotone commit'), number]));

/// This end's half of a new connection.
class Half {
  Half._(this._keys, this.number);

  static Future<Half> make({List<int>? secret, List<int>? number}) async {
    final pair = await DartX25519().newKeyPairFromSeed(secret ?? randomBytes(32));
    return Half._(await pair.extract(), number ?? randomBytes(32));
  }

  final SimpleKeyPairData _keys;
  final List<int> number;

  String get public => hex(_keys.publicKey.bytes);

  /// [first] and [second]: the greetings as they went over the wire, the opener's first.
  Joined join(String theirPublic, String first, String second, {required bool opener}) {
    final theirs = unhex(theirPublic);
    if (theirs.length != 32) throw const FormatException('not a key');
    final shared = (DartX25519().sharedSecretSync(
      keyPairData: _keys,
      remotePublicKey: SimplePublicKey(theirs, type: KeyPairType.x25519),
    ) as SecretKeyData).bytes;
    if (shared.every((b) => b == 0)) throw const FormatException('a key that gives nothing away');
    final said = _sha([
      utf8.encode(first),
      [0],
      utf8.encode(second),
    ]);
    // HKDF, for one block each.
    final base = c.Hmac(c.sha256, said).convert(shared).bytes;
    List<int> key(String what) => c.Hmac(c.sha256, base).convert([...utf8.encode(what), 1]).bytes;
    final (a, b) = (key('duotone opener'), key('duotone answerer'));
    return Joined._(hex(key('duotone bind')), said, Seal._(opener ? a : b), Seal._(opener ? b : a));
  }
}

class Joined {
  Joined._(this.bind, this._said, this.out, this.into);

  /// What the proof of a key is for.
  final String bind;
  final List<int> _said;
  final Seal out, into;

  /// Six digits, the same at both ends unless someone is in between. [number]: the opener's.
  String code(List<int> number) {
    final h = _sha([utf8.encode('duotone code'), _said, number]);
    final n = ByteData.sublistView(Uint8List.fromList(h)).getUint32(0) % 1000000;
    final s = '$n'.padLeft(6, '0');
    return '${s.substring(0, 3)} ${s.substring(3)}';
  }
}

/// One direction of a connection.
class Seal {
  Seal._(List<int> key) : _key = SecretKeyData(key);
  static final _cipher = DartChacha20.poly1305Aead();
  final SecretKeyData _key;
  int _count = 0;

  Uint8List _nonce() {
    final n = Uint8List(12);
    ByteData.sublistView(n).setUint64(4, _count++, Endian.little);
    return n;
  }

  Future<Uint8List> close(String text) async {
    final box = await _cipher.encrypt(utf8.encode(text), secretKey: _key, nonce: _nonce());
    return Uint8List.fromList([...box.cipherText, ...box.mac.bytes]);
  }

  /// Throws at anything the other end didn't seal, or not as its next.
  Future<String> open(List<int> sealed) async {
    if (sealed.length < 16) throw const FormatException('too short');
    final end = sealed.length - 16;
    final box = SecretBox(sealed.sublist(0, end), nonce: _nonce(), mac: Mac(sealed.sublist(end)));
    return utf8.decode(await _cipher.decrypt(box, secretKey: _key));
  }
}
