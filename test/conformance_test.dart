import 'dart:convert';
import 'dart:io';

import 'package:bivrotha/bivrotha_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

Map<String, dynamic> _fixture() {
  final f = File('testdata/mobile-conformance.json').existsSync()
      ? File('testdata/mobile-conformance.json')
      : File('../react-native/mobile-conformance.json');
  return jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
}

void main() {
  for (final c in (_fixture()['cases'] as List).cast<Map<String, dynamic>>()) {
    test(c['name'], () async {
      final storage = MemoryStorage(); // survives "restart": shared by every client
      final sent = <List<String>>[];
      final paths = <String>[];
      var net = 'ok';
      final edge = MockClient((req) async {
        if (net == 'offline') throw http.ClientException('offline');
        if (net == '503') return http.Response('', 503);
        paths.add('${req.url.path}?${req.url.query}');
        sent.add([
          for (final e in (jsonDecode(req.body)['events'] as List)) e['eventName'] as String
        ]);
        return http.Response('{}', 200);
      });
      Bivrotha make() => Bivrotha(propertyKey: 'pk', storage: storage, client: edge);
      var client = make();
      for (final s in (c['steps'] as List).cast<Map<String, dynamic>>()) {
        switch (s['do']) {
          case 'track':
            await client.track(s['name'] as String);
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
      expect(sent, x['sent']);
      if (x['path'] != null) expect(paths.first, x['path']);
      if (x['storageEmpty'] == true) expect(storage.m, isEmpty);
      if (x['queueEmpty'] == true) {
        expect(jsonDecode(storage.m['bvr_q'] ?? '[]'), isEmpty);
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
}
