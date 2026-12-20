import 'dart:convert';

import 'package:bivrotha/bivrotha_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

// RC-50 paging and RC-58 mix: the typed request fields, the answer's nextCursor, mix and each item's
// strategy, and recommendationPages (sdk/conformance.d/rc-p21.json, requestsClient).

const _pages = [
  '{"recId":"r","strategy":"mix","mix":[{"strategy":"for_you","share":0.5,"served":1},'
      '{"strategy":"newest","share":0.5,"served":1,"fallback":"cold_start"}],'
      '"items":[{"id":"a","score":0.5,"strategy":"for_you"},{"id":"b","score":0.5,"strategy":"newest"}],"nextCursor":"c1"}',
  '{"recId":"r","strategy":"mix","items":[{"id":"c","score":0.5,"strategy":"for_you"}],"nextCursor":"c2"}',
  '{"recId":"r","strategy":"mix","items":[{"id":"d","score":0.5}]}',
];

void main() {
  test('pages follow the cursor until it is absent', () async {
    final bodies = <Map<String, dynamic>>[];
    final edge = MockClient((req) async {
      if (req.url.path != '/v1/recommend') return http.Response('{}', 202);
      final b = jsonDecode(req.body) as Map<String, dynamic>;
      bodies.add(b);
      return http.Response(_pages[b['cursor'] == null ? 0 : (b['cursor'] == 'c1' ? 1 : 2)], 200);
    });
    final c = Bivrotha(propertyKey: 'pk', storage: MemoryStorage(), endpoint: 'https://e', client: edge);
    await c.setConsent(ConsentStatus.granted);
    await c.setPersonalization(true);
    final got = await c
        .recommendationPages(const RecommendRequest(slot: 'grid', limit: 2, fields: ['price']))
        .toList();
    expect(got.map((p) => p.items.map((i) => i.id).toList()), [
      ['a', 'b'],
      ['c'],
      ['d']
    ]);
    expect(got[0].nextCursor, 'c1');
    expect(got[2].nextCursor, isNull);
    expect(got[0].items.map((i) => i.strategy), ['for_you', 'newest']);
    expect(got[0].mix!.map((m) => [m.strategy, m.share, m.served, m.fallback]), [
      ['for_you', 0.5, 1, null],
      ['newest', 0.5, 1, 'cold_start'],
    ]);
    expect(bodies, hasLength(3));
    expect(bodies[0]['paging'], true);
    expect(bodies[0]['slot'], 'grid');
    expect(bodies[0]['subject'], isNotNull);
    // a cursor continues its list: only limit, fields and cursor, never the subject
    for (final (i, cursor) in [(1, 'c1'), (2, 'c2')]) {
      expect(bodies[i].keys.toSet(), {'cursor', 'limit', 'fields'});
      expect(bodies[i]['cursor'], cursor);
      expect(bodies[i]['limit'], 2);
    }
  });

  test('mix is sent as given', () async {
    late Map<String, dynamic> sent;
    final edge = MockClient((req) async {
      if (req.url.path == '/v1/recommend') sent = jsonDecode(req.body) as Map<String, dynamic>;
      return http.Response('{"strategy":"mix","items":[]}', 200);
    });
    final c = Bivrotha(propertyKey: 'pk', storage: MemoryStorage(), endpoint: 'https://e', client: edge);
    await c.setConsent(ConsentStatus.granted);
    await c.recommendations(const RecommendRequest(slot: 'home', mix: [
      RecommendMixEntry('for_you', 3),
      RecommendMixEntry('similar', 1, itemId: 'sku-1'),
    ]));
    final mix = (sent['mix'] as List).cast<Map<String, dynamic>>();
    expect(mix.map((m) => m['strategy']), ['for_you', 'similar']);
    expect(mix.map((m) => m['share']), [3, 1]);
    expect(mix[1]['itemId'], 'sku-1');
    expect(mix[0].containsKey('itemId'), isFalse);
  });
}
