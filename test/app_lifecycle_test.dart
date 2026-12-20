import 'dart:convert';
import 'dart:io';

import 'package:bivrotha/bivrotha_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

// EV-48: install and update detection, the life-cycle events and the push receipts, driven by the
// `appLifecycle` and `pushReceipts` sections of sdk/conformance.d/ev-p17.json.

List<Map<String, dynamic>> _cases(String section) {
  // the merged sdk/conformance.json (conformance.d/ev-p17.json is merged into it); testdata/ in a mirror
  final f = File('testdata/conformance.json').existsSync()
      ? File('testdata/conformance.json')
      : File('../conformance.json');
  final root = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
  return ((root[section] as Map<String, dynamic>)['cases'] as List).cast<Map<String, dynamic>>();
}

const _kept = {
  'cold', 'from', 'previous_version', 'previous_build', 'link', 'utm_source', 'utm_medium',
  'message_id', 'campaign_id', 'journey_id', 'channel', 'action',
};

class _Edge {
  final events = <Map<String, dynamic>>[];
  late final client = MockClient((req) async {
    events.addAll((jsonDecode(req.body)['events'] as List).cast<Map<String, dynamic>>());
    return http.Response('{}', 202);
  });

  /// [eventName, attributes] of every event, attributes narrowed to the ones the cases name.
  List<List<Object?>> get shape => [
        for (final e in events)
          [
            e['eventName'],
            {
              for (final a in (e['attributes'] as Map<String, dynamic>).entries)
                if (_kept.contains(a.key)) a.key: a.value
            }
          ]
      ];
}

Bivrotha _make(_Edge e, Storage s, {HostInfo host = const HostInfo(), bool auto = true}) => Bivrotha(
    propertyKey: 'pk', storage: s, endpoint: 'https://e', batchSize: 100, client: e.client, host: host, autoLifecycle: auto);

void main() {
  for (final c in _cases('appLifecycle')) {
    test('lifecycle: ${c['name']}', () async {
      final app = c['app'] as Map<String, dynamic>;
      final stored = c['stored'] as Map<String, dynamic>?;
      final s = MemoryStorage();
      if (stored != null) {
        s.m['bvr_app_ver'] = stored['version'] as String;
        s.m['bvr_app_build'] = stored['build'] as String;
      }
      final e = _Edge();
      final auto = c['autoLifecycle'] != false;
      final bvr = _make(e, s, host: HostInfo(appVersion: app['version'] as String, appBuild: app['build'] as String), auto: auto);
      if (c['consent'] == 'granted') await bvr.setConsent(ConsentStatus.granted);
      if (auto) {
        for (final st in (c['steps'] as List).cast<Map<String, dynamic>>()) {
          switch (st['do']) {
            case 'start':
              await bvr.trackInstallOrUpdate();
              await bvr.track('app_opened', {'cold': true});
            case 'foreground':
              await bvr.track('app_opened', {'cold': false});
            case 'background':
              await bvr.track('app_backgrounded');
              await bvr.flush();
            default:
              await bvr.openUri(Uri.parse(st['url'] as String));
          }
        }
      }
      await bvr.flush();
      expect(jsonDecode(jsonEncode(e.shape)), (c['expect'] as Map<String, dynamic>)['events']);
      final want = ((c['expect'] as Map<String, dynamic>)['stored'] ?? stored) as Map<String, dynamic>?;
      expect(s.m['bvr_app_ver'], want?['version']);
      expect(s.m['bvr_app_build'], want?['build']);
    });
  }

  test('a version seen before consent is written when consent is granted', () async {
    final s = MemoryStorage();
    final e = _Edge();
    final bvr = _make(e, s, host: const HostInfo(appVersion: '2.4.1', appBuild: '311'));
    await bvr.trackInstallOrUpdate();
    expect(s.m, isEmpty); // nothing stored before consent
    await bvr.setConsent(ConsentStatus.granted);
    expect(s.m['bvr_app_ver'], '2.4.1');
    await bvr.flush();
    expect(e.shape.map((x) => x[0]), ['app_installed']);
  });

  test('an app without a version says nothing about installs', () async {
    final e = _Edge();
    final bvr = _make(e, MemoryStorage());
    await bvr.setConsent(ConsentStatus.granted);
    await bvr.trackInstallOrUpdate();
    await bvr.flush();
    expect(e.events, isEmpty);
  });

  for (final c in _cases('pushReceipts')) {
    test('push: ${c['name']}', () async {
      final e = _Edge();
      final bvr = _make(e, MemoryStorage());
      if (c['consent'] == 'granted') await bvr.setConsent(ConsentStatus.granted);
      for (final st in (c['steps'] as List).cast<Map<String, dynamic>>()) {
        if (st['do'] == 'pushReceived') {
          await bvr.pushReceived(st['payload']);
        } else {
          await bvr.pushOpened(st['payload'], action: st['action'] as String?);
        }
      }
      await bvr.flush();
      expect(jsonDecode(jsonEncode(e.shape)), (c['expect'] as Map<String, dynamic>)['events']);
    });
  }
}
