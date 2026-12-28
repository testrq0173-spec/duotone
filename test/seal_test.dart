import 'package:flutter_test/flutter_test.dart';
import 'package:music_mobile/player/seal.dart';

void main() {
  /// The same numbers are in the PC's `src/seal.rs`.
  test('comes to the same as the PC', () async {
    final a = await Half.make(secret: List.filled(32, 1), number: List.filled(32, 3));
    final b = await Half.make(secret: List.filled(32, 2), number: List.filled(32, 4));
    final x = a.join(b.public, 'one', 'two', opener: true);
    final got = [
      a.public,
      commit(a.number),
      x.bind,
      x.code(a.number),
      hex(await x.out.close('hello')),
      hex(await x.out.close('again')),
    ];
    expect(got, const [
      'a4e09292b651c278b9772c569f5fa9bb13d906b46ab68c9df9dc2b4409f8a209',
      'a2cd0e3b4b3932cf38c0a8aace1e2298c1a9064a0ca051ca9e558c9add84d38a',
      'c28cf83fc5b61406f6b741020719416cc7777836472ba77f05541a531203133b',
      '663 288',
      'a0e1582aff4fb6711f41b92e588a9a47f3de7a1826',
      'a58f8a8af8058751edf07a3a3265e78fa6fe757924',
    ]);
  });

  test('both ends read each other, and nothing else', () async {
    final (a, b) = (await Half.make(), await Half.make());
    final x = a.join(b.public, 'one', 'two', opener: true);
    final y = b.join(a.public, 'one', 'two', opener: false);
    expect(x.bind, y.bind);
    expect(x.code(a.number), y.code(a.number));
    final said = await x.out.close('क्या');
    expect(await y.into.open(said), 'क्या');
    await expectLater(y.into.open(said), throwsA(anything)); // A repeat.
    final changed = await y.out.close('pause');
    changed[0] ^= 1;
    await expectLater(x.into.open(changed), throwsA(anything));
    expect(b.join(a.public, 'one', '2', opener: false).bind, isNot(x.bind));
    expect(() => a.join('00' * 32, 'one', 'two', opener: true), throwsA(anything));
  });
}
