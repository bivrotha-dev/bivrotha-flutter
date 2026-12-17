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

const sdkVersion = '0.2.0';
const _qkey = 'bvr_q';
const _akey = 'bvr_aid';
const _pkey = 'bvr_pz';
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

/// FNV-1a 64 over salt, flag and subject (each followed by 0xff), top 53 bits as [0, 1).
/// Identical to engine/crates/experiment `bucket` and every other SDK. Uses BigInt so it is
/// exact on the web too, where Dart ints are doubles.
double bucket(String salt, String flag, String subject) {
  final mask = (BigInt.one << 64) - BigInt.one;
  final prime = BigInt.parse('100000001b3', radix: 16);
  var h = BigInt.parse('cbf29ce484222325', radix: 16);
  for (final p in [salt, flag, subject]) {
    for (final b in [...utf8.encode(p), 0xff]) {
      h = ((h ^ BigInt.from(b)) * prime) & mask;
    }
  }
  return (h >> 11).toDouble() / 9007199254740992.0; // 2^53
}

class Flag {
  Flag({
    required this.key,
    required this.enabled,
    required this.defaultVariant,
    required this.variants,
    this.audience,
    this.rolloutPct,
  });

  factory Flag.fromJson(Map<String, dynamic> j) => Flag(
        key: j['key'] as String,
        enabled: j['enabled'] == true,
        defaultVariant: (j['default_variant'] as String?) ?? 'control',
        variants: [
          for (final v in (j['variants'] as List? ?? const []).cast<Map<String, dynamic>>())
            (key: v['key'] as String, weight: (v['weight'] as num? ?? 0).toDouble()),
        ],
        audience: j['audience'] as String?,
        rolloutPct: (j['rollout_pct'] as num?)?.toDouble(),
      );

  final String key;
  final bool enabled;
  final String defaultVariant;
  final List<({String key, double weight})> variants;
  final String? audience;
  final double? rolloutPct;
}

/// Pure local evaluation; mirrors the engine so server and SDK agree.
({String variant, bool exposure}) evaluate(Flag f, String subject, [List<String> segments = const []]) {
  final def = (variant: f.defaultVariant, exposure: false);
  final total = f.variants.fold<double>(0, (s, v) => s + v.weight);
  if (!f.enabled || total == 0 || subject.isEmpty) return def;
  final a = f.audience;
  if (a != null && a.isNotEmpty && !segments.contains(a)) return def;
  final pct = (f.rolloutPct ?? 100).clamp(0, 100);
  if (bucket('rollout', f.key, subject) * 100 >= pct) return def;
  var at = bucket('variant', f.key, subject) * total;
  for (final v in f.variants) {
    if (at < v.weight) return (variant: v.key, exposure: true);
    at -= v.weight;
  }
  return def;
}

/// 'interest.*' style glob: '*' matches any run of characters.
bool globMatch(String pattern, String s) =>
    RegExp('^${pattern.split('*').map(RegExp.escape).join('.*')}\$').hasMatch(s);

const _campaign = {'utm_source', 'utm_medium', 'utm_campaign', 'utm_term', 'utm_content'};

/// utm_* attribution plus scheme://host/path from a deep link; the rest of the query is never sent.
Map<String, Object?> attributionFromUri(Uri u) {
  if (!u.hasScheme) return {};
  final out = <String, Object?>{'link': u.replace(query: '', fragment: '').toString().replaceAll(RegExp(r'[?#]+$'), '')};
  Map<String, String> q;
  try {
    q = u.queryParameters;
  } catch (_) {
    return out; // malformed escapes: keep the link only
  }
  for (final e in q.entries) {
    final k = e.key.toLowerCase();
    if (_campaign.contains(k) && e.value.isNotEmpty) out[k] = e.value;
  }
  return out;
}

class BivrothaException implements Exception {
  BivrothaException(this.status);
  final int status;
  @override
  String toString() => 'BivrothaException: status $status';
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
  bool _personalization = false;
  List<Map<String, dynamic>> _mem = [];
  String _anon = uuidv7();
  String? _accountId;
  String? _screen;
  bool _sending = false;
  Future<void> _chain = Future.value();
  Future<Map<String, Flag>>? _flags;
  final Set<String> _exposed = {};

  ConsentStatus get consent => _status;
  bool get personalization => _personalization;

  /// The id the edge knows this user by: the account id once identified, else the anonymous id.
  String get subjectId => _accountId ?? _anon;

  /// Runs queue read-modify-write steps one at a time, so concurrent track() calls never lose events.
  Future<T> _serial<T>(Future<T> Function() fn) {
    final run = _chain.then((_) => fn());
    _chain = run.then((_) {}, onError: (_) {});
    return run;
  }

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
      if (await storage.getItem(_pkey) == '1') _personalization = true;
      final pending = _mem;
      _mem = [];
      await _serial(() async => _save([...await _load(), ...pending]));
      await flush();
    } else if (s != ConsentStatus.granted && was == ConsentStatus.granted) {
      _mem = [];
      _personalization = false;
      _flags = null;
      await storage.removeItem(_qkey);
      await storage.removeItem(_akey);
      await storage.removeItem(_pkey);
      // revoke notice carries no profile data and is never stored
      try {
        await _post([_make('consent.revoke', {})]);
      } catch (_) {}
    }
    if (s == ConsentStatus.denied) _mem = [];
  }

  /// Grants or withdraws the personalization purpose (flags, features, recommendations).
  Future<void> setPersonalization(bool on) async {
    _personalization = on;
    if (!on) _flags = null;
    if (_status != ConsentStatus.granted) return;
    if (on) {
      await storage.setItem(_pkey, '1');
    } else {
      await storage.removeItem(_pkey);
    }
  }

  /// Records a screen view (attributes.screen, plus the previous screen as attributes.from).
  Future<void> screen(String name, [Map<String, Object?> attrs = const {}]) {
    final from = _screen;
    _screen = name;
    return track('screen_view', {...attrs, 'screen': name, if (from != null) 'from': from});
  }

  /// Records the device push token (FCM or APNs) so journeys can reach this install; sent only after consent.
  Future<void> setPushToken(String token, {String provider = 'fcm'}) =>
      track(r'$push_token', {'provider': provider, 'token': token});

  /// Tracks deep_link_opened with utm_* attribution; the rest of the query is never sent.
  Future<void> openUri(Uri uri) => track('deep_link_opened', attributionFromUri(uri));

  bool get _canPersonalize => _status == ConsentStatus.granted && _personalization;

  /// Variant for [key], evaluated locally; fails closed to [fallback] without personalization consent.
  Future<String> variant(String key, {List<String> segments = const [], String fallback = 'control'}) async {
    if (!_canPersonalize) return fallback;
    Map<String, Flag> flags;
    try {
      flags = await (_flags ??= _loadFlags());
    } catch (_) {
      _flags = null;
      return fallback; // a flag read must never crash the app
    }
    final f = flags[key];
    if (f == null) return fallback;
    final d = evaluate(f, subjectId, segments);
    if (d.exposure && _exposed.add(key)) await track(r'$exposure', {'flag': key, 'variant': d.variant});
    return d.variant;
  }

  /// Re-reads the flag document on the next [variant] call.
  void refreshFlags() => _flags = null;

  Future<Map<String, Flag>> _loadFlags() async {
    final res = await _client.get(Uri.parse('$endpoint/v1/flags?k=${Uri.encodeQueryComponent(propertyKey)}'));
    if (res.statusCode < 200 || res.statusCode >= 300) throw BivrothaException(res.statusCode);
    final list = ((jsonDecode(res.body) as Map<String, dynamic>)['flags'] as List? ?? const []);
    return {for (final j in list.cast<Map<String, dynamic>>()) j['key'] as String: Flag.fromJson(j)};
  }

  /// Profile features matching any glob (e.g. 'interest.*'); empty without personalization consent.
  Future<Map<String, double>> features(List<String> patterns) async {
    if (!_canPersonalize) return {};
    final res = await _client.get(Uri.parse('$endpoint/v1/profiles/${Uri.encodeComponent(subjectId)}/features'
        '?k=${Uri.encodeQueryComponent(propertyKey)}&purpose=personalization'));
    if (res.statusCode < 200 || res.statusCode >= 300) throw BivrothaException(res.statusCode);
    final out = <String, double>{};
    for (final f in ((jsonDecode(res.body) as Map<String, dynamic>)['features'] as List? ?? const [])
        .cast<Map<String, dynamic>>()) {
      final k = f['key'] as String;
      // protojson omits zero-valued doubles
      if (patterns.any((p) => globMatch(p, k))) out[k] = (f['value'] as num? ?? 0).toDouble();
    }
    return out;
  }

  /// The one recommend body (docs/recommendations.md). Without consent nothing is sent and the
  /// result is empty; with consent but no personalization the subject is left out, so the edge
  /// answers non-personally (trending, then popular).
  Future<Recommendations> recommendWith(RecommendRequest q) async {
    if (_status != ConsentStatus.granted) {
      return const Recommendations(fallback: 'no_consent', items: []);
    }
    final res = await _client.post(
      Uri.parse('$endpoint/v1/recommend?k=${Uri.encodeQueryComponent(propertyKey)}'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode(q.toJson(subject: _personalization ? subjectId : null)),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) throw BivrothaException(res.statusCode);
    return Recommendations.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  /// Re-ranks candidate item ids for this user (`candidateIds` mode); empty without personalization.
  Future<List<RecItem>> recommend(List<String> candidateIds, {int limit = 6}) async {
    if (!_canPersonalize) return [];
    return (await recommendWith(RecommendRequest(candidateIds: candidateIds, limit: limit))).items;
  }

  Future<void> track(String name, [Map<String, Object?> attrs = const {}]) async {
    if (_status == ConsentStatus.denied) return;
    final e = _make(name, attrs);
    if (_status == ConsentStatus.unknown) {
      _mem = _tail([..._mem, e]);
      return;
    }
    final n = await _serial(() async {
      final q = _tail([...await _load(), e]);
      await _save(q);
      return q.length;
    });
    if (n >= batchSize) await flush();
  }

  Future<void> identify(String accountId) async {
    _accountId = accountId;
    await track('identify');
  }

  Future<void> reset() async {
    _accountId = null;
    _anon = uuidv7();
    _mem = [];
    _flags = null;
    _exposed.clear();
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
        await _serial(() async => _save((await _load()).skip(batch.length).toList()));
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
      // the edge rejects events without a purpose; events only leave after analytics consent
      'purposes': ['PURPOSE_ANALYTICS'],
      // context is a closed proto message on the edge: unknown keys reject the whole event
      'context': {if (locale != null) 'locale': locale},
      'attributes': attributes,
      'provenance': {'sdk': 'bivrotha-flutter', 'sdkVersion': sdkVersion},
    };
  }
}

/// The one recommend body (docs/recommendations.md). Every field is optional.
class RecommendRequest {
  const RecommendRequest({
    this.slot,
    this.catalog,
    this.strategy,
    this.itemId,
    this.segmentId,
    this.candidateIds,
    this.seenIds,
    this.filters,
    this.rules,
    this.limit,
    this.purpose,
    this.fields,
  });

  final String? slot, catalog, strategy, itemId, segmentId, purpose;
  final List<String>? candidateIds, seenIds, fields;

  /// Sent as-is: see docs/recommendations.md section 6.
  final Map<String, Object?>? filters, rules;
  final int? limit;

  Map<String, Object?> toJson({String? subject}) => {
        if (subject != null) 'subject': subject,
        if (slot != null) 'slot': slot,
        if (catalog != null) 'catalog': catalog,
        if (strategy != null) 'strategy': strategy,
        if (itemId != null) 'itemId': itemId,
        if (segmentId != null) 'segmentId': segmentId,
        if (candidateIds != null) 'candidateIds': candidateIds,
        if (seenIds != null) 'seenIds': seenIds,
        if (filters != null) 'filters': filters,
        if (rules != null) 'rules': rules,
        if (limit != null) 'limit': limit,
        if (purpose != null) 'purpose': purpose,
        if (fields != null) 'fields': fields,
      };
}

class RecItem {
  const RecItem(this.id, this.score, {this.reasonCode, this.reasonText, this.fields = const {}});

  final String id;
  final double score;
  final String? reasonCode, reasonText;

  /// Catalog fields as returned (title, url, image, price, currency, ...).
  final Map<String, Object?> fields;

  factory RecItem.fromJson(Map<String, dynamic> j) {
    final reason = j['reason'] as Map<String, dynamic>?;
    return RecItem(
      (j['id'] ?? j['itemId']) as String,
      (j['score'] as num? ?? 0).toDouble(), // protojson omits zero doubles
      reasonCode: reason?['code'] as String?,
      reasonText: reason?['text'] as String?,
      fields: {
        for (final e in j.entries)
          if (!const {'id', 'itemId', 'score', 'reason'}.contains(e.key)) e.key: e.value,
      },
    );
  }
}

/// The recommend response. Send [recId] with recommendation_shown / clicked / converted.
class Recommendations {
  const Recommendations({this.recId, this.strategy, this.fallback, required this.items});

  final String? recId, strategy, fallback;
  final List<RecItem> items;

  factory Recommendations.fromJson(Map<String, dynamic> j) => Recommendations(
        recId: j['recId'] as String?,
        strategy: j['strategy'] as String?,
        fallback: j['fallback'] as String?,
        items: [
          for (final i in (j['items'] as List? ?? const []).cast<Map<String, dynamic>>())
            if (i['id'] != null || i['itemId'] != null) RecItem.fromJson(i),
        ],
      );
}
