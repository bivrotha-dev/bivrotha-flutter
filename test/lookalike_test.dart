import 'dart:convert';
import 'dart:io';

import 'package:bivrotha/bivrotha_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

// The lookalike section of sdk/conformance.json (testdata/ in the mirror).
void main() {
  final file = File('testdata/conformance.json').existsSync()
      ? File('testdata/conformance.json')
      : File('../conformance.json');
  final cases = (jsonDecode(file.readAsStringSync())['lookalike']['cases'] as List).cast<Map<String, dynamic>>();
  for (final c in cases) {
    test('lookalike: ${c['name']}', () async {
      final seen = <Object?>[];
      final want = c['request'] as Map<String, dynamic>?;
      final client = MockClient((req) async {
        final h = want?['headers'] as Map<String, dynamic>?;
        seen.add({
          'method': req.method,
          'path': req.url.path,
          if (h != null) 'headers': {for (final k in h.keys) k: req.headers[k]},
          'body': jsonDecode(req.body),
        });
        return http.Response(jsonEncode(c['response']), (c['status'] as int?) ?? 200);
      });
      final bv = Bivrotha(propertyKey: 'pk', storage: MemoryStorage(), endpoint: 'https://e', client: client);
      if (c['visitorToken'] != null) bv.setVisitorToken(c['visitorToken'] as String);
      final call = c['call'] as Map<String, dynamic>;
      final opts = (call['options'] as Map<String, dynamic>?) ?? const {};
      Future<Map<String, dynamic>> run() => call['op'] == 'lookalike'
          ? bv.lookalike(call['context'] as Map<String, dynamic>?, opts)
          : bv.lookalikeScore(call['seed'] as String, opts);
      final typed = c['error'];
      if (typed is Map) {
        await expectLater(
            run(),
            throwsA(isA<BivrothaException>()
                .having((e) => e.status, 'status', typed['status'])
                .having((e) => e.code, 'code', typed['code'])));
        expect(seen, [want]);
        return;
      }
      if (c['error'] == true) {
        expect(run, throwsArgumentError);
        expect(seen, isEmpty);
        return;
      }
      expect(await run(), c['result']);
      expect(seen, [want]);
    });
  }

  // The recommend section: candidates pass through, removed comes back typed.
  final recs = (jsonDecode(file.readAsStringSync())['recommend']['cases'] as List).cast<Map<String, dynamic>>();
  for (final c in recs) {
    test('recommend: ${c['name']}', () async {
      final want = c['request'] as Map<String, dynamic>;
      Map<String, dynamic>? sent;
      final client = MockClient((req) async {
        if (req.url.path != want['path']) return http.Response('{}', 200); // consent flush etc.
        sent = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(c['response']), 200);
      });
      final bv = Bivrotha(propertyKey: 'pk', storage: MemoryStorage(), endpoint: 'https://e', client: client);
      await bv.setConsent(ConsentStatus.granted);
      final body = (c['call'] as Map<String, dynamic>)['body'] as Map<String, dynamic>;
      final out = await bv.recommendations(RecommendRequest(
        catalog: body['catalog'] as String?,
        candidates: (body['candidates'] as List?)?.cast<Map<String, Object?>>(),
        limit: body['limit'] as int?,
      ));
      // subject is the SDK's own (consent-gated); the rest of the body passes through
      for (final k in ['catalog', 'candidates', 'limit']) {
        expect(sent![k], (want['body'] as Map)[k], reason: k);
      }
      final result = c['result'] as Map<String, dynamic>;
      expect(out.recId, result['recId']);
      expect(out.strategy, result['strategy']);
      expect(out.variant, result['variant']);
      expect(out.fallback, result['fallback']);
      expect(out.personalized, result['personalized']);
      // most cases of the section do not name `removed`; the ones that do pin it
      if (result.containsKey('removed')) {
        expect([for (final r in out.removed) {'id': r.id, 'reason': r.reason}], result['removed']);
      }
    });
  }
}
