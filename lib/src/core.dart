import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

enum ConsentStatus { granted, denied, unknown }

/// Minimal key-value persistence; the Flutter layer supplies a file-backed one.
abstract interface class Storage {
  Future<String?> getItem(String k);
  Future<void> setItem(String k, String v);
  Future<void> removeItem(String k);
}

class MemoryStorage implements Storage {
  final Map<String, String> m = {};
  @override
  Future<String?> getItem(String k) async => m[k];
  @override
  Future<void> setItem(String k, String v) async => m[k] = v;
  @override
  Future<void> removeItem(String k) async => m.remove(k);
}

const sdkVersion = '0.1.0';
const _qkey = 'bvr_q';
const _akey = 'bvr_aid';
final _rng = Random.secure();

String uuidv7([int? now]) {
  final b = List<int>.generate(16, (_) => _rng.nextInt(256));
  var t = now ?? DateTime.now().millisecondsSinceEpoch;
  for (var i = 5; i >= 0; i--) {
    b[i] = t % 256;
    t ~/= 256;
  }
  b[6] = (b[6] & 0x0f) | 0x70;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
}

/// Consent starts unknown: events wait in memory only, nothing touches disk or network.
/// denied drops events; granted persists the queue to storage and sends batches.
class Bivrotha {
  Bivrotha({
    required this.propertyKey,
    required this.storage,
    String endpoint = 'https://edge.bivrotha.com',
    this.batchSize = 20,
    this.maxQueue = 500,
    this.locale,
    http.Client? client,
    int Function()? now,
  })  : endpoint = endpoint.replaceAll(RegExp(r'/$'), ''),
        _client = client ?? http.Client(),
        _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  final String propertyKey;
  final String endpoint;
  final Storage storage;
  final int batchSize;
  final int maxQueue;
  final String? locale;
  final http.Client _client;
  final int Function() _now;

  ConsentStatus _status = ConsentStatus.unknown;
  List<Map<String, dynamic>> _mem = [];
  String _anon = uuidv7();
  String? _accountId;
  bool _sending = false;

  ConsentStatus get consent => _status;

  Future<void> setConsent(ConsentStatus s) async {
    final was = _status;
    _status = s;
    if (s == ConsentStatus.granted && was != ConsentStatus.granted) {
      final saved = await storage.getItem(_akey);
      if (saved != null) {
        _anon = saved;
      } else {
        await storage.setItem(_akey, _anon);
      }
      await _save([...await _load(), ..._mem]);
      _mem = [];
      await flush();
    } else if (s != ConsentStatus.granted && was == ConsentStatus.granted) {
      _mem = [];
      await storage.removeItem(_qkey);
      await storage.removeItem(_akey);
      // revoke notice carries no profile data and is never stored
      try {
        await _post([_make('consent.revoke', {})]);
      } catch (_) {}
    }
    if (s == ConsentStatus.denied) _mem = [];
  }

  Future<void> track(String name, [Map<String, Object?> attrs = const {}]) async {
    if (_status == ConsentStatus.denied) return;
    final e = _make(name, attrs);
    if (_status == ConsentStatus.unknown) {
      _mem = _tail([..._mem, e]);
      return;
    }
    final q = _tail([...await _load(), e]);
    await _save(q);
    if (q.length >= batchSize) await flush();
  }

  Future<void> identify(String accountId) async {
    _accountId = accountId;
    await track('identify');
  }

  Future<void> reset() async {
    _accountId = null;
    _anon = uuidv7();
    _mem = [];
    await storage.removeItem(_qkey);
    if (_status == ConsentStatus.granted) await storage.setItem(_akey, _anon);
  }

  /// Sends queued batches until empty or a transient failure; at-least-once, eventId dedupes.
  Future<void> flush() async {
    if (_status != ConsentStatus.granted || _sending) return;
    _sending = true;
    try {
      while (true) {
        final q = await _load();
        if (q.isEmpty) return;
        final batch = q.take(batchSize).toList();
        final http.Response res;
        try {
          res = await _post(batch);
        } catch (_) {
          return; // offline: keep on disk, retry on next flush
        }
        final c = res.statusCode;
        final ok = c >= 200 && c < 300;
        final permanent = c >= 400 && c < 500 && c != 408 && c != 429;
        if (!ok && !permanent) return;
        await _save((await _load()).skip(batch.length).toList());
      }
    } finally {
      _sending = false;
    }
  }

  List<Map<String, dynamic>> _tail(List<Map<String, dynamic>> q) =>
      q.length > maxQueue ? q.sublist(q.length - maxQueue) : q;

  Future<http.Response> _post(List<Map<String, dynamic>> events) => _client.post(
        Uri.parse('$endpoint/v1/batch?k=${Uri.encodeQueryComponent(propertyKey)}'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'events': events}),
      );

  Future<List<Map<String, dynamic>>> _load() async {
    try {
      return (jsonDecode(await storage.getItem(_qkey) ?? '[]') as List)
          .cast<Map<String, dynamic>>();
    } catch (_) {
      return [];
    }
  }

  Future<void> _save(List<Map<String, dynamic>> q) => storage.setItem(_qkey, jsonEncode(q));

  Map<String, dynamic> _make(String eventName, Map<String, Object?> attributes) {
    final now = _now();
    return {
      'eventId': uuidv7(now),
      'eventName': eventName,
      'schemaVersion': 1,
      'occurredAt': DateTime.fromMillisecondsSinceEpoch(now, isUtc: true).toIso8601String(),
      'subject': {'propertyIdScoped': _anon, if (_accountId != null) 'accountId': _accountId},
      'context': {if (locale != null) 'locale': locale},
      'attributes': attributes,
      'provenance': {'sdk': 'bivrotha-flutter', 'sdkVersion': sdkVersion},
    };
  }
}
