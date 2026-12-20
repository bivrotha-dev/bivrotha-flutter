import 'dart:convert';

import 'package:bivrotha/bivrotha_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const flagJson =
    '{"flags":[{"key":"checkout","enabled":true,"default_variant":"control","variants":[{"key":"treatment","weight":1}]}]}';

class FakeEdge {
  final routes = <String, String>{};
  final reads = <http.Request>[];
  final events = <Map<String, dynamic>>[];
  var readStatus = 200;
  late final client = MockClient((req) async {
    if (req.url.path == '/v1/batch') {
      events.addAll((jsonDecode(req.body)['events'] as List).cast<Map<String, dynamic>>());
      return http.Response('{}', 202);
    }
    reads.add(req);
    final hit = routes.entries.where((e) => req.url.path.endsWith(e.key));
    return http.Response(hit.isEmpty ? '{}' : hit.first.value, readStatus);
  });
}

Bivrotha make(FakeEdge e, [Storage? s]) => Bivrotha(
    propertyKey: 'pk', storage: s ?? MemoryStorage(), endpoint: 'https://e', batchSize: 1, client: e.client);

void main() {
  test('setSizes sends the entries and leaves unset keys out', () async {
    final e = FakeEdge()..routes['/preferences'] = '{"values":{}}';
    final c = make(e);
    await c.setConsent(ConsentStatus.granted);
    await c.setSizes(const [
      SizeEntry(domain: 'shoes', value: '10.5', system: 'us', scale: 'mens'),
      SizeEntry(domain: 'tops', value: 'M'),
    ]);
    final req = e.reads.last;
    expect(req.method, 'PUT');
    expect(jsonDecode(req.body), {
      'values': {
        'sizes': [
          {'domain': 'shoes', 'value': '10.5', 'system': 'us', 'scale': 'mens'},
          {'domain': 'tops', 'value': 'M'},
        ],
      },
    });
  });

  test('saved searches list, save and remove', () async {
    final e = FakeEdge()..routes['/standing-queries'] = '{"queries":[{"id":"coats"}]}';
    final c = make(e);
    await c.setConsent(ConsentStatus.granted);
    expect((await c.savedSearches()).first['id'], 'coats');
    await c.saveSearch('a b', {'query': 'wool coat'});
    expect(e.reads.last.method, 'PUT');
    expect(e.reads.last.url.path, endsWith('/standing-queries/a%20b'));
    expect(jsonDecode(e.reads.last.body), {'query': 'wool coat'});
    await c.removeSearch('a b');
    expect(e.reads.last.method, 'DELETE');
  });

  test('fails closed with no network call until both consents are given', () async {
    final e = FakeEdge()..routes['/v1/flags'] = flagJson;
    final c = make(e);
    expect(await c.variant('checkout'), 'control');
    await c.setConsent(ConsentStatus.granted);
    expect(await c.variant('checkout', fallback: 'off'), 'off');
    expect(await c.features(['*']), isEmpty);
    expect(await c.recommend(['a']), isEmpty);
    expect(e.reads, isEmpty);
  });

  test('flags evaluate locally with one exposure', () async {
    final e = FakeEdge()..routes['/v1/flags'] = flagJson;
    final c = make(e);
    await c.setConsent(ConsentStatus.granted);
    await c.setPersonalization(true);
    expect(await c.variant('checkout'), 'treatment');
    expect(await c.variant('checkout'), 'treatment');
    expect(await c.variant('missing', fallback: 'x'), 'x');
    expect(e.reads, hasLength(1));
    expect(e.events.where((x) => x['eventName'] == r'$exposure'), hasLength(1));
  });

  test('a raised epoch sends the exposure again, the same epoch does not (AJ-83)', () async {
    String doc(int epoch) =>
        '{"flags":[{"key":"checkout","enabled":true,"default_variant":"control","variants":[{"key":"treatment","weight":1}],"epoch":$epoch}]}';
    final e = FakeEdge()..routes['/v1/flags'] = doc(0);
    final c = make(e);
    await c.setConsent(ConsentStatus.granted);
    await c.setPersonalization(true);
    int exposures() => e.events.where((x) => x['eventName'] == r'$exposure').length;
    for (var i = 0; i < 2; i++) {
      await c.variant('checkout');
    }
    expect(exposures(), 1);
    e.routes['/v1/flags'] = doc(1);
    c.refreshFlags();
    for (var i = 0; i < 2; i++) {
      await c.variant('checkout');
    }
    expect(exposures(), 2);
    c.refreshFlags();
    for (var i = 0; i < 2; i++) {
      await c.variant('checkout');
    }
    expect(exposures(), 2);
  });

  test('flag read failure returns the fallback', () async {
    final e = FakeEdge()..readStatus = 500;
    final c = make(e);
    await c.setConsent(ConsentStatus.granted);
    await c.setPersonalization(true);
    expect(await c.variant('checkout', fallback: 'safe'), 'safe');
  });

  test('features and recommend', () async {
    final e = FakeEdge()
      ..routes['/features'] =
          '{"features":[{"key":"affinity:commerce.footwear","value":0.7},{"key":"affinity:commerce.bags"},{"key":"ltv","value":3}]}'
      ..routes['/v1/recommend'] = '{"items":[{"itemId":"b","score":2},{"itemId":"a"}]}';
    final c = make(e);
    await c.setConsent(ConsentStatus.granted);
    await c.setPersonalization(true);
    await c.identify('acct 1');
    expect(await c.features(['affinity:*']), {'affinity:commerce.footwear': 0.7, 'affinity:commerce.bags': 0.0});
    expect(e.reads.last.url.toString().replaceAll('%2A', '*'), 'https://e/v1/profiles/acct%201/features?k=pk&purpose=personalization&keys=affinity%3A*');
    final recs = await c.recommend(['a', 'b'], limit: 2);
    expect(recs.map((r) => r.id), ['b', 'a']);
    expect(recs.map((r) => r.score), [2.0, 0.0]);
    final body = jsonDecode(e.reads.last.body) as Map<String, dynamic>;
    expect(body['subject'], 'acct 1');
    expect(body['candidateIds'], ['a', 'b']);
    expect(body.containsKey('subjectId'), isFalse);
  });

  test('recommendations carries the whole response; recommendWith is the deprecated alias', () async {
    final e = FakeEdge()
      ..routes['/v1/recommend'] = '{"recId":"r1","strategy":"trending","variant":"b","fallback":"no_consent",'
          '"personalized":false,"items":[{"id":"x","score":3}],"removed":[{"id":"z","reason":"seen"}]}';
    final c = make(e);
    await c.setConsent(ConsentStatus.granted);
    final out = await c.recommendations(const RecommendRequest(slot: 'home'));
    expect(out.recId, 'r1');
    expect(out.strategy, 'trending');
    expect(out.variant, 'b');
    expect(out.fallback, 'no_consent');
    expect(out.personalized, isFalse);
    expect(out.items.single.id, 'x');
    expect(out.removed.single.id, 'z');
    // ignore: deprecated_member_use_from_same_package
    expect((await c.recommendWith(const RecommendRequest(slot: 'home'))).recId, 'r1');
  });

  test('recommendations sends the one body, non-personal without personalization', () async {
    final e = FakeEdge()
      ..routes['/v1/recommend'] = '{"recId":"r1","strategy":"trending","items":[{"id":"x","score":3,'
          '"reason":{"code":"trending","text":"Trending now"},"title":"Shoe"}]}';
    final c = make(e);
    expect((await c.recommendations(const RecommendRequest(slot: 'home'))).items, isEmpty);
    expect(e.reads, isEmpty); // no consent: nothing sent
    await c.setConsent(ConsentStatus.granted);
    final out = await c.recommendations(const RecommendRequest(
        catalog: 'shop', strategy: 'similar', itemId: 'sku-1', filters: {'inStock': true}, limit: 4));
    expect(out.recId, 'r1');
    expect(out.items.single.reasonCode, 'trending');
    expect(out.items.single.fields['title'], 'Shoe');
    final body = jsonDecode(e.reads.last.body) as Map<String, dynamic>;
    expect(body.containsKey('subject'), isFalse); // personalization off: non-personal answer
    expect(body, {'catalog': 'shop', 'strategy': 'similar', 'itemId': 'sku-1', 'filters': {'inStock': true},
        'limit': 4});
  });

  test('personalization survives restart and revoke purges it', () async {
    final e = FakeEdge();
    final s = MemoryStorage();
    final c = make(e, s);
    await c.setConsent(ConsentStatus.granted);
    await c.setPersonalization(true);
    final c2 = make(e, s);
    await c2.setConsent(ConsentStatus.granted);
    expect(c2.personalization, isTrue);
    await c2.setConsent(ConsentStatus.denied);
    expect(c2.personalization, isFalse);
    expect(s.m.containsKey('bvr_pz'), isFalse);
  });

  test('evaluate respects audience and rollout; glob escapes', () {
    Flag f({String? audience, double? pct}) => Flag(
        key: 'checkout',
        enabled: true,
        defaultVariant: 'control',
        variants: [(key: 't', weight: 1, value: null)],
        audience: audience,
        rolloutPct: pct);
    expect(evaluate(f(audience: 'vip'), 'u1').variant, 'control');
    expect(evaluate(f(audience: 'vip'), 'u1', ['vip']).variant, 't');
    expect(evaluate(f(pct: 0), 'u1').exposure, isFalse);
    expect(globMatch('a.b*', 'a.bc'), isTrue);
    expect(globMatch('a.b*', 'axbc'), isFalse);
  });

  test('rule variants and typed values (ruleset v2)', () async {
    final e = FakeEdge()
      ..routes['/v1/flags'] = jsonEncode({
        'environment': 'prod',
        'flags': [
          {
            'key': 'limit',
            'enabled': true,
            'default_variant': 'low',
            'type': 'number',
            'rollout_pct': 0,
            'variants': [
              {'key': 'low', 'weight': 1, 'value': 10},
              {'key': 'high', 'weight': 1, 'value': 20},
            ],
            'rules': [
              {
                'conditions': [
                  {'attr': 'trait.plan', 'op': 'eq', 'value': 'pro'}
                ],
                'variant': 'high',
              }
            ],
          }
        ],
      });
    final c = make(e);
    await c.setConsent(ConsentStatus.granted);
    await c.setPersonalization(true);
    expect(await c.variant('limit', traits: {'plan': 'pro'}), 'high');
    expect(await c.value('limit', 0, traits: {'plan': 'pro'}), 20);
    expect(await c.value('limit', 0.0), 10.0);
    expect(await c.value('limit', 'x'), 'x');
    expect(await c.value('missing', 5), 5);
  });

  test('screens, deep links, push token and wire shape', () async {
    final e = FakeEdge();
    final c = make(e);
    await c.setConsent(ConsentStatus.granted);
    await c.screen('Home');
    await c.screen('Cart');
    await c.openUri(Uri.parse('myapp://product/1?utm_source=mail&token=secret#x'));
    await c.setPushToken('tok');
    expect(e.events[1]['attributes'], {'screen': 'Cart', 'from': 'Home'});
    expect(e.events[2]['attributes'], {'link': 'myapp://product/1', 'utm_source': 'mail'});
    expect(e.events[3]['attributes'], {'provider': 'fcm', 'token': 'tok'});
    for (final ev in e.events) {
      expect(ev['purposes'], ['PURPOSE_ANALYTICS']);
    }
  });

  test('concurrent tracks never lose events', () async {
    final e = FakeEdge();
    final c = Bivrotha(propertyKey: 'pk', storage: MemoryStorage(), client: e.client);
    await c.setConsent(ConsentStatus.granted);
    await Future.wait([for (var i = 0; i < 5; i++) c.track('e$i')]);
    await c.flush();
    expect(e.events.map((x) => x['eventName']), ['e0', 'e1', 'e2', 'e3', 'e4']);
  });

  test('alias, group, kill switch, account cap, profile and preferences', () async {
    final e = FakeEdge()
      ..routes['/preferences'] = '{"values":{"tone":"short"}}'
      ..routes['/v1/sdk-config'] = '{"maxAccountsPerDevice":2}'
      ..routes[''] = '{"known":true}';
    final c = make(e);
    await c.setConsent(ConsentStatus.granted);
    await c.refreshConfig();
    final first = c.subjectId;
    await c.alias('old-anon');
    await c.group('acme', {'plan': 'pro'});
    await c.identify('a1');
    await c.identify('a2');
    await c.reset();
    final anon = c.subjectId;
    await c.identify('a3'); // third account on a cap of 2: fresh anonymous id
    expect(e.events.last['subject']['propertyIdScoped'], isNot(anon));
    expect(first, isNotEmpty);
    expect(e.events.firstWhere((x) => x['eventName'] == 'alias')['attributes']['previousId'],
        'old-anon');
    expect(e.events.firstWhere((x) => x['eventName'] == 'identify')['attributes'][r'$group_id'],
        'acme');
    expect(await c.profile(), isNull);
    await c.setPersonalization(true);
    expect(await c.profile(explain: true), {'known': true});
    expect(e.reads.last.url.queryParameters['explain'], '1');
    expect(await c.setPreferences({'tone': 'short'}), {
      'values': {'tone': 'short'}
    });
    expect(e.reads.last.method, 'PUT');
    e.routes['/v1/sdk-config'] = '{"enabled":false}';
    await c.refreshConfig();
    final n = e.events.length;
    await c.track('x');
    expect(e.events.length, n);
  });

  test('candidates and removed', () {
    final b = const RecommendRequest(candidates: [
      {'id': 'n', 'brand': 'Nike', 'size': 10.5},
    ]).toJson(subject: 's1');
    expect((b['candidates'] as List).first, {'id': 'n', 'brand': 'Nike', 'size': 10.5});
    final r = Recommendations.fromJson(
        jsonDecode('{"items":[],"removed":[{"id":"v1","reason":"seen"}]}') as Map<String, dynamic>);
    expect(r.removed.single.id, 'v1');
    expect(r.removed.single.reason, 'seen');
  });
}
