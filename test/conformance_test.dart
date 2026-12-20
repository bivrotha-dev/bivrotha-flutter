import 'dart:convert';
import 'dart:io';

import 'package:bivrotha/bivrotha_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

Map<String, dynamic> _fixture() {
  final f = File('testdata/conformance.json').existsSync()
      ? File('testdata/conformance.json')
      : File('../conformance.json');
  return (jsonDecode(f.readAsStringSync()) as Map<String, dynamic>)['mobile'] as Map<String, dynamic>;
}

Map<String, dynamic> _vectors() {
  final f = File('testdata/flags-v2-vectors.json').existsSync()
      ? File('testdata/flags-v2-vectors.json')
      : File('../flags-v2-vectors.json');
  return jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
}

Map<String, dynamic> _section(String name) {
  final f = File('testdata/conformance.json').existsSync()
      ? File('testdata/conformance.json')
      : File('../conformance.json');
  return (jsonDecode(f.readAsStringSync()) as Map<String, dynamic>)[name] as Map<String, dynamic>;
}

/// An event as the edge reads it: the batch's `defaults` fill its gaps (subject, context and
/// provenance merge one level deep, every other key is a whole value the event's own wins over).
Map<String, dynamic> _withDefaults(Map<String, dynamic> e, Object? defaults) {
  final out = {...e};
  for (final d in ((defaults as Map<String, dynamic>?) ?? const {}).entries) {
    if (d.key == 'sentAt') continue;
    final mine = out[d.key];
    out[d.key] = mine is Map && d.value is Map ? <String, dynamic>{...(d.value as Map), ...mine} : (mine ?? d.value);
  }
  return out;
}

/// Runs the `mobile` step language against a recording edge; returns every event sent, defaults applied.
Future<List<Map<String, dynamic>>> _drive(
    List<Map<String, dynamic>> steps, Bivrotha Function(http.Client edge) make) async {
  final out = <Map<String, dynamic>>[];
  final edge = MockClient((req) async {
    final b = jsonDecode(req.body) as Map<String, dynamic>;
    for (final e in (b['events'] as List).cast<Map<String, dynamic>>()) {
      out.add(_withDefaults(e, b['defaults']));
    }
    return http.Response('{}', 200);
  });
  final client = make(edge);
  for (final s in steps) {
    switch (s['do']) {
      case 'track':
        await client.track(s['name'] as String);
      case 'flush':
        await client.flush();
      case 'consent':
        await client.setConsent(ConsentStatus.values.byName(s['state'] as String));
      default:
        fail('unknown step ${s['do']}');
    }
  }
  return out;
}

void main() {
  // Flags ruleset v2, shared with the engine and every SDK: sdk/flags-v2-vectors.json
  final v2 = _vectors();
  final flags = {
    for (final j in (v2['flags'] as List).cast<Map<String, dynamic>>()) j['key'] as String: Flag.fromJson(j)
  };
  for (final c in (v2['cases'] as List).cast<Map<String, dynamic>>()) {
    test('flags v2: ${c['name']}', () {
      final x = c['ctx'] as Map<String, dynamic>;
      final d = evaluateWith(flags[c['flag']]!,
          subject: x['subject'] as String? ?? '',
          personalization: x['personalization'] == true,
          segments: (x['segments'] as List? ?? const []).cast<String>(),
          traits: (x['traits'] as Map<String, dynamic>?) ?? const {},
          environment: x['environment'] as String?,
          now: x['now'] as int?);
      final want = c['expect'] as Map<String, dynamic>;
      expect(d.variant, want['variant']);
      expect(d.value, equals(want['value']));
      expect(d.exposure, want['exposure']);
    });
  }
  final inv = _fixture()['invariants'] as Map<String, dynamic>;
  for (final v in (_fixture()['bucket'] as List).cast<Map<String, dynamic>>()) {
    test('bucket ${v['salt']}/${v['flag']}/${v['subject']}', () {
      expect(bucket(v['salt'], v['flag'], v['subject']).toStringAsFixed(12), v['value']);
    });
  }
  // a case that `requires` an ability (e.g. "timer": a fake clock) is skipped: this runner has none
  final cases = (_fixture()['cases'] as List).cast<Map<String, dynamic>>();
  // a case naming `sdks` without flutter is not for this runner
  for (final c in cases.where(
      (c) => c['requires'] == null && (c['sdks'] == null || (c['sdks'] as List).contains('flutter')))) {
    test(c['name'], () async {
      final storage = MemoryStorage(); // survives "restart": shared by every client
      final sent = <List<String>>[];
      final events = <Map<String, dynamic>>[];
      final paths = <String>[];
      final bodies = <Map<String, dynamic>>[];
      var net = 'ok';
      final edge = MockClient((req) async {
        if (net == 'offline') throw http.ClientException('offline');
        if (net == '503') return http.Response('', 503);
        paths.add('${req.url.path}?${req.url.query}');
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        bodies.add(body);
        final evs = (body['events'] as List).cast<Map<String, dynamic>>();
        events.addAll([for (final e in evs) _withDefaults(e, body['defaults'])]);
        sent.add([for (final e in evs) e['eventName'] as String]);
        return http.Response('{}', 200);
      });
      Bivrotha make() => Bivrotha(propertyKey: 'pk', storage: storage, client: edge);
      var client = make();
      for (final s in (c['steps'] as List).cast<Map<String, dynamic>>()) {
        switch (s['do']) {
          case 'track':
            for (var i = 0; i < ((s['times'] as int?) ?? 1); i++) {
              await client.track(s['name'] as String);
            }
          case 'flush':
            await client.flush();
          case 'consent':
            await client.setConsent(ConsentStatus.values.byName(s['state'] as String));
          case 'net':
            net = s['state'] as String;
          case 'restart':
            client = make();
          default:
            fail('unknown step ${s['do']}');
        }
      }
      final x = c['expect'] as Map<String, dynamic>;
      if (x['sent'] != null) expect(sent, x['sent']);
      if (x['sentCounts'] != null) expect([for (final b in sent) b.length], x['sentCounts']);
      for (final e in events) {
        expect(e['eventId'], matches(RegExp(inv['eventId'] as String)));
        expect(e['purposes'], contains(inv['purpose']));
        expect(e['schemaVersion'], inv['schemaVersion']);
      }
      final wire = x['wire'] as Map<String, dynamic>?;
      if (wire != null) {
        final first = bodies.first;
        for (final k in (wire['defaults'] as List).cast<String>()) {
          expect((first['defaults'] as Map).containsKey(k), isTrue, reason: 'defaults.$k');
        }
        for (final k in (wire['eventsOmit'] as List).cast<String>()) {
          for (final e in first['events'] as List) {
            expect((e as Map).containsKey(k), isFalse, reason: 'event.$k');
          }
        }
      }
      if (x['path'] != null) expect(paths.first, x['path']);
      if (x['storageEmpty'] == true) expect(storage.m, isEmpty);
      if (x['queueEmpty'] == true) {
        expect(jsonDecode(storage.m['bvr_q'] ?? '[]'), isEmpty);
      }
    });
  }

  // The app id header (EV-70): sdk/conformance.json "appId" section; a case naming `sdks` without flutter is skipped.
  final appCases = ((jsonDecode((File('testdata/conformance.json').existsSync()
              ? File('testdata/conformance.json')
              : File('../conformance.json'))
          .readAsStringSync()) as Map<String, dynamic>)['appId']['cases'] as List)
      .cast<Map<String, dynamic>>();
  for (final c in appCases.where((c) => c['sdks'] == null || (c['sdks'] as List).contains('flutter'))) {
    test('app id: ${c['name']}', () async {
      final headers = <String?>[];
      final edge = MockClient((req) async {
        headers.add(req.headers['X-Bivrotha-App']);
        return http.Response('{}', 200);
      });
      final client = Bivrotha(propertyKey: 'pk', storage: MemoryStorage(), client: edge, appId: c['appId'] as String?);
      for (final s in (c['steps'] as List).cast<Map<String, dynamic>>()) {
        switch (s['do']) {
          case 'track':
            await client.track(s['name'] as String);
          case 'flush':
            await client.flush();
          case 'consent':
            await client.setConsent(ConsentStatus.values.byName(s['state'] as String));
          default:
            fail('unknown step ${s['do']}');
        }
      }
      expect(headers, isNotEmpty);
      final want = (c['expect'] as Map<String, dynamic>)['header'];
      for (final h in headers) {
        expect(h, want);
      }
    });
  }

  // Deterministic event ids (EV-18): sdk/conformance.json "eventIdFrom".
  for (final c in (_section('eventIdFrom')['cases'] as List).cast<Map<String, dynamic>>()) {
    test('eventIdFrom: ${c['name']}', () {
      expect(eventIdFrom(c['namespace'] as String, (c['parts'] as List).cast<String>()), c['expected']);
    });
  }
  test('eventIdFrom needs a namespace', () {
    expect(() => eventIdFrom('', ['a']), throwsArgumentError);
  });

  // W3C trace context (DX-107): "trace"; cases for server SDKs only are skipped.
  for (final c in (_section('trace')['cases'] as List)
      .cast<Map<String, dynamic>>()
      .where((c) => c['sdks'] == null || (c['sdks'] as List).contains('flutter'))) {
    test('trace: ${c['name']}', () async {
      final tp = c['traceparent'] as String?;
      final sent = await _drive([
        {'do': 'consent', 'state': 'granted'},
        {'do': 'track', 'name': 'a'},
        {'do': 'flush'},
      ], (edge) => Bivrotha(propertyKey: 'pk', storage: MemoryStorage(), client: edge, traceparent: () => tp));
      expect(sent, hasLength(1));
      expect(sent.single['traceparent'], (c['expect'] as Map)['traceparent']);
    });
  }
  test('trace: a throwing option sends none, and a per-event traceparent wins', () async {
    const good = '00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01';
    final sent = <Map<String, dynamic>>[];
    final c = Bivrotha(
        propertyKey: 'pk',
        storage: MemoryStorage(),
        traceparent: () => throw StateError('no tracer'),
        client: MockClient((req) async {
          sent.addAll((jsonDecode(req.body)['events'] as List).cast<Map<String, dynamic>>());
          return http.Response('{}', 200);
        }));
    await c.setConsent(ConsentStatus.granted);
    await c.track('a');
    await c.trackWith('b', traceparent: good);
    await c.trackWith('c', traceparent: 'junk');
    await c.flush();
    expect([for (final e in sent) e['traceparent']], [null, good, null]);
  });
  test('validTraceparent', () {
    expect(validTraceparent(null), isNull);
    expect(validTraceparent(42), isNull);
    expect(validTraceparent('00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01'), isNotNull);
  });

  // Typed context and the session id (EV-21, EV-22): "typedContext"; the init is the JS shape.
  for (final c in (_section('typedContext')['cases'] as List)
      .cast<Map<String, dynamic>>()
      .where((c) => c['sdks'] == null || (c['sdks'] as List).contains('flutter'))) {
    test('typed context: ${c['name']}', () async {
      final own = (c['init'] as Map<String, dynamic>?)?['sessionId'] as String?;
      final sent = await _drive((c['steps'] as List).cast<Map<String, dynamic>>(),
          (edge) => Bivrotha(propertyKey: 'pk', storage: MemoryStorage(), client: edge, sessionId: own == null ? null : () => own));
      final x = c['expect'] as Map<String, dynamic>;
      expect(sent, isNotEmpty);
      final ids = {for (final e in sent) (e['context'] as Map)['sessionId']};
      if (x['sessionId'] == 'same') {
        expect(ids, hasLength(1));
        expect(ids.single, isNotEmpty);
      } else if (x['sessionId'] != null) {
        expect(ids, {x['sessionId']});
      }
      for (final e in sent) {
        expect(e['context'], containsPair('sessionId', isA<String>()));
        for (final k in ((x['context'] as Map<String, dynamic>?) ?? const {}).entries) {
          expect((e['context'] as Map)[k.key], k.value);
        }
      }
    });
  }

  test('the session id rolls after the timeout, the property\'s sdk-config value winning', () async {
    var t = 1000000;
    final sent = <Map<String, dynamic>>[];
    final c = Bivrotha(
        propertyKey: 'pk',
        storage: MemoryStorage(),
        now: () => t,
        sessionTimeoutMs: 60000,
        client: MockClient((req) async {
          if (req.url.path.contains('sdk-config')) return http.Response('{"sessionTimeoutSeconds":120}', 200);
          sent.addAll((jsonDecode(req.body)['events'] as List).cast<Map<String, dynamic>>());
          return http.Response('{}', 200);
        }));
    await c.setConsent(ConsentStatus.granted);
    await c.track('a');
    t += 90000; // past the option, inside the property's 120 s
    await c.track('b');
    await c.refreshConfig();
    t += 90000;
    await c.track('c');
    t += 130000; // past the property's timeout
    await c.track('d');
    await c.flush();
    final ids = [for (final e in sent) (e['context'] as Map)['sessionId']];
    expect(ids, hasLength(4));
    expect(ids[1], isNot(ids[0])); // 90 s > 60 s before the config arrived
    expect(ids[2], ids[1]); // 90 s < 120 s now
    expect(ids[3], isNot(ids[2]));
  });

  test('the typed context carries host, screen, network and campaign, never an unknown key', () async {
    final sent = <Map<String, dynamic>>[];
    final c = Bivrotha(
        propertyKey: 'pk',
        storage: MemoryStorage(),
        host: const HostInfo(
            os: 'android', osVersion: '15', deviceModel: 'Pixel 9', appName: 'buyer', appVersion: '3.2.0',
            appBuild: '412', appNamespace: 'com.example.buyer', installSource: 'play_store'),
        client: MockClient((req) async {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          sent.addAll([for (final e in (body['events'] as List).cast<Map<String, dynamic>>()) _withDefaults(e, body['defaults'])]);
          return http.Response('{}', 200);
        }));
    await c.setConsent(ConsentStatus.granted);
    c.setNetworkType('wifi');
    c.setScreenMetrics(412, 915, 2.6);
    await c.openUri(Uri.parse('myapp://x?utm_source=mail&utm_campaign=spring&secret=1'));
    await c.screen('Home');
    await c.flush();
    final ctx = sent.last['context'] as Map<String, dynamic>;
    expect(ctx['surface'], 'android');
    expect(ctx['app'], {
      'name': 'buyer', 'version': '3.2.0', 'build': '412', 'namespace': 'com.example.buyer', 'installSource': 'play_store',
    });
    expect(ctx['os'], {'name': 'Android', 'version': '15'});
    expect(ctx['device'], {'model': 'Pixel 9', 'type': 'mobile'});
    expect(ctx['network'], {'type': 'wifi'});
    expect(ctx['screen'], {'width': 412, 'height': 915, 'density': 2.6, 'name': 'Home'});
    expect(ctx['campaign'], {'source': 'mail', 'name': 'spring'});
    const proto = {'locale', 'sessionId', 'surface', 'app', 'os', 'device', 'screen', 'campaign', 'network'};
    expect(ctx.keys.toSet().difference(proto), isEmpty);
  });

  test('toWireBatch hoists what the batch shares and stamps sentAt once', () {
    final a = {'eventId': '1', 'purposes': ['p'], 'subject': {'propertyIdScoped': 'x'}, 'context': {'sessionId': 's', 'screen': {'name': 'A'}}};
    final b = {'eventId': '2', 'purposes': ['p'], 'subject': {'propertyIdScoped': 'x'}, 'context': {'sessionId': 's', 'screen': {'name': 'B'}}};
    final w = toWireBatch([a, b], '2026-01-01T00:00:00.000Z');
    expect(w['defaults'], {
      'sentAt': '2026-01-01T00:00:00.000Z',
      'purposes': ['p'],
      'subject': {'propertyIdScoped': 'x'},
      'context': {'sessionId': 's'},
    });
    expect(w['events'], [
      {'eventId': '1', 'context': {'screen': {'name': 'A'}}},
      {'eventId': '2', 'context': {'screen': {'name': 'B'}}},
    ]);
    expect(a.containsKey('purposes'), isTrue); // the queue's long form is not touched
    expect(toWireBatch([a], 'now')['defaults'], {'sentAt': 'now'});
  });

  test('wire shape and 4xx drop', () async {
    final storage = MemoryStorage();
    Map<String, dynamic>? ev;
    var status = 400;
    final c = Bivrotha(
      propertyKey: 'pk',
      storage: storage,
      endpoint: 'https://e/',
      locale: 'en',
      client: MockClient((req) async {
        ev = (jsonDecode(req.body)['events'] as List).first as Map<String, dynamic>;
        return http.Response('', status);
      }),
    );
    await c.setConsent(ConsentStatus.granted);
    await c.identify('u1');
    await c.flush();
    expect(ev!['subject']['accountId'], 'u1');
    expect(ev!['provenance']['sdk'], 'bivrotha-flutter');
    expect(jsonDecode(storage.m['bvr_q']!), isEmpty);
  });

  test('the body decides whether a failed batch is kept (DX-81)', () async {
    for (final (code, body, kept) in [
      (500, '{"error":"internal","retryable":false}', false),
      (400, '{"error":"x","retryable":true}', true),
      (503, '', true),
      (400, '', false),
    ]) {
      final storage = MemoryStorage();
      final c = Bivrotha(
        propertyKey: 'pk',
        storage: storage,
        endpoint: 'https://e/',
        locale: 'en',
        client: MockClient((req) async => http.Response(body, code)),
      );
      await c.setConsent(ConsentStatus.granted);
      await c.identify('u1');
      await c.flush();
      expect((jsonDecode(storage.m['bvr_q']!) as List).isNotEmpty, kept, reason: '$code $body');
    }
  });
}
