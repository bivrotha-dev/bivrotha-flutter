import 'dart:convert';

import 'package:bivrotha/bivrotha_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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

  test('quota_exceeded keeps the queue, sends nothing until resetsAt and exposes its detail (OP-45)', () async {
    var requests = 0;
    var answer = {
      'error': 'quota_exceeded', // no retryable: an older server
      'meter': 'accepted_events',
      'scope': 'plan',
      'limit': 100000,
      'used': 100000,
      'resetsAt': '2027-01-01T00:00:00Z',
      'upgradeUrl': 'https://app.bivrotha.com/billing?orgId=o1',
    };
    var now = DateTime.utc(2026, 12, 20).millisecondsSinceEpoch;
    final storage = MemoryStorage();
    final bv = Bivrotha(
        propertyKey: 'bvp_x',
        storage: storage,
        now: () => now,
        client: MockClient((req) async {
          requests++;
          return requests == 1 ? http.Response(jsonEncode(answer), 429) : http.Response('{"accepted":1}', 202);
        }));
    await bv.setConsent(ConsentStatus.granted);
    await bv.track('a');
    await bv.flush();
    await bv.flush(); // paused until resetsAt
    expect(requests, 1);
    now = DateTime.utc(2027, 1, 1, 0, 0, 1).millisecondsSinceEpoch;
    await bv.flush(); // the queue was kept: it goes out now
    expect(requests, 2);

    final e = _quotaOf429(answer);
    expect(e, isA<QuotaExceededException>());
    expect(e.meter, 'accepted_events');
    expect(e.scope, 'plan');
    expect(e.limit, 100000);
    expect(e.used, 100000);
    expect(e.resetsAt, '2027-01-01T00:00:00Z');
    expect(e.upgradeUrl, 'https://app.bivrotha.com/billing?orgId=o1');
    expect(e.retryable, false);
  });
}

QuotaExceededException _quotaOf429(Map<String, Object?> body) => QuotaExceededException(429,
    meter: body['meter'] as String?, scope: body['scope'] as String?, limit: body['limit'] as int?,
    used: body['used'] as int?, resetsAt: body['resetsAt'] as String?, upgradeUrl: body['upgradeUrl'] as String?);
