import 'package:bivrotha/bivrotha_core.dart';
import 'package:test/test.dart';

// The vectors of sdk/conformance.json `credentialPrefix`, client = browser.
Bivrotha make(String key) => Bivrotha(propertyKey: key, storage: MemoryStorage(), endpoint: 'https://e');

void main() {
  test('refuses a secret key or a management token', () {
    for (final key in ['bvk_topsecret', 'bvpat_x']) {
      expect(
          () => make(key),
          throwsA(isA<BivrothaException>()
              .having((e) => e.code, 'code', 'secret_key_in_client')
              .having((e) => e.toString(), 'message', isNot(contains('topsecret')))));
    }
  });

  test('accepts a public key and a foreign prefix', () {
    make('bvp_x');
    make('pk_live_x'); // one warning, still initialises
  });
}
