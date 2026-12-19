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
  for (final c in cases.where((c) => c['requires'] == null)) {
    test(c['name'], () async {
      final storage = MemoryStorage(); // survives "restart": shared by every client
      final sent = <List<String>>[];
      final events = <Map<String, dynamic>>[];
      final paths = <String>[];
      var net = 'ok';
      final edge = MockClient((req) async {
        if (net == 'offline') throw http.ClientException('offline');
        if (net == '503') return http.Response('', 503);
        paths.add('${req.url.path}?${req.url.query}');
        final evs = (jsonDecode(req.body)['events'] as List).cast<Map<String, dynamic>>();
        events.addAll(evs);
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
