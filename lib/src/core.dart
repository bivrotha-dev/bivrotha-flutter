import 'dart:async' show FutureOr;
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io' show Platform;
import 'dart:math';

import 'package:http/http.dart' as http;

import 'routes.g.dart';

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

const sdkVersion = '0.5.0';
const _qkey = 'bvr_q';
const _akey = 'bvr_aid';
const _pkey = 'bvr_pz';
const _ackey = 'bvr_acc';
const _vkey = 'bvr_app_ver';
const _bkey = 'bvr_app_build';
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

String _uuidText(List<int> b) {
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
}

// Plain SHA-1, so event ids are synchronous and need no crypto dependency. Every step is masked
// to 32 bits, so it is exact on the web too.
List<int> _sha1(List<int> data) {
  const m = 0xffffffff;
  int rotl(int x, int k) => ((x << k) | (x >> (32 - k))) & m;
  final bits = data.length * 8;
  final p = <int>[...data, 0x80];
  while (p.length % 64 != 56) {
    p.add(0);
  }
  p.addAll([0, 0, 0, 0]); // messages stay under 512 MB
  for (var i = 3; i >= 0; i--) {
    p.add((bits >> (i * 8)) & 0xff);
  }
  var h0 = 0x67452301, h1 = 0xefcdab89, h2 = 0x98badcfe, h3 = 0x10325476, h4 = 0xc3d2e1f0;
  final w = List<int>.filled(80, 0);
  for (var off = 0; off < p.length; off += 64) {
    for (var t = 0; t < 16; t++) {
      w[t] = ((p[off + t * 4] << 24) | (p[off + t * 4 + 1] << 16) | (p[off + t * 4 + 2] << 8) | p[off + t * 4 + 3]) & m;
    }
    for (var t = 16; t < 80; t++) {
      w[t] = rotl(w[t - 3] ^ w[t - 8] ^ w[t - 14] ^ w[t - 16], 1);
    }
    var a = h0, b = h1, c = h2, d = h3, e = h4;
    for (var t = 0; t < 80; t++) {
      final int f, k;
      if (t < 20) {
        f = (b & c) | (~b & m & d);
        k = 0x5a827999;
      } else if (t < 40) {
        f = b ^ c ^ d;
        k = 0x6ed9eba1;
      } else if (t < 60) {
        f = (b & c) | (b & d) | (c & d);
        k = 0x8f1bbcdc;
      } else {
        f = b ^ c ^ d;
        k = 0xca62c1d6;
      }
      final next = (rotl(a, 5) + f + e + k + w[t]) & m;
      e = d;
      d = c;
      c = rotl(b, 30);
      b = a;
      a = next;
    }
    h0 = (h0 + a) & m;
    h1 = (h1 + b) & m;
    h2 = (h2 + c) & m;
    h3 = (h3 + d) & m;
    h4 = (h4 + e) & m;
  }
  return [
    for (final x in [h0, h1, h2, h3, h4]) ...[x >> 24, (x >> 16) & 0xff, (x >> 8) & 0xff, x & 0xff],
  ];
}

// RFC 4122 name-based UUID, version 5: SHA-1 of the namespace bytes followed by the name.
List<int> _uuid5(List<int> namespace, String name) {
  final id = _sha1([...namespace, ...utf8.encode(name)]).sublist(0, 16);
  id[6] = (id[6] & 0x0f) | 0x50;
  id[8] = (id[8] & 0x3f) | 0x80;
  return id;
}

const _dnsNamespace = [0x6b, 0xa7, 0xb8, 0x10, 0x9d, 0xad, 0x11, 0xd1, 0x80, 0xb4, 0x00, 0xc0, 0x4f, 0xd4, 0x30, 0xc8];

/// A deterministic event id (EV-18): a UUIDv5 whose namespace is UUIDv5(DNS namespace, [namespace])
/// and whose name is [parts] joined with U+001F, as UTF-8. Use the ids of the fact itself as the
/// parts (`eventIdFrom('orders', ['shop-1', 'o-1'])`), so every system that reports the fact, in
/// every SDK, derives the same id and the edge accepts the first send and answers `duplicate` to the
/// rest. Parts must not contain U+001F.
String eventIdFrom(String namespace, List<String> parts) {
  if (namespace.isEmpty) throw ArgumentError.value(namespace, 'namespace', 'must be a non-empty string');
  return _uuidText(_uuid5(_uuid5(_dnsNamespace, namespace), parts.join('\x1f')));
}

final _traceparentRe = RegExp(r'^[0-9a-f]{2}-([0-9a-f]{32})-([0-9a-f]{16})-[0-9a-f]{2}$');

/// The traceparent when it is valid W3C trace context (DX-107: lowercase hex, version not ff, trace
/// and parent id not all zero), else null. The edge drops an invalid one, so the SDK never sends it.
String? validTraceparent(Object? v) {
  if (v is! String) return null;
  final m = _traceparentRe.firstMatch(v);
  if (m == null || v.startsWith('ff-')) return null;
  if (!RegExp('[1-9a-f]').hasMatch(m.group(1)!) || !RegExp('[1-9a-f]').hasMatch(m.group(2)!)) return null;
  return v;
}

const _mergedKeys = ['context', 'subject', 'provenance'];
const _wholeKeys = ['purposes', 'consentRef'];

bool _wireSame(Object? a, Object? b) => jsonEncode(a) == jsonEncode(b);

/// The body of one POST /v1/batch (EV-20): `defaults` holds the fields identical across the whole
/// batch (a single event hoists nothing; `context`, `subject` and `provenance` are merged one level
/// deep) plus one `sentAt`, the client clock when the batch is sent, never when an event was queued;
/// `events` drop the hoisted fields. The edge fills each event's gaps from `defaults`, so the batch
/// means the same as the long form, which the on-disk queue keeps.
Map<String, dynamic> toWireBatch(List<Map<String, dynamic>> batch, String sentAt) {
  final events = [for (final e in batch) <String, dynamic>{...e}];
  final defaults = <String, dynamic>{'sentAt': sentAt};
  if (events.length >= 2) {
    for (final key in _wholeKeys) {
      final first = events.first[key];
      if (first != null && events.every((e) => _wireSame(e[key], first))) {
        defaults[key] = first;
        for (final e in events) {
          e.remove(key);
        }
      }
    }
    for (final key in _mergedKeys) {
      final first = events.first[key];
      if (first is! Map || !events.every((e) => e[key] is Map)) continue;
      final shared = <String, dynamic>{};
      for (final sub in first.keys) {
        final everywhere = events.every((e) {
          final part = e[key] as Map;
          return part.containsKey(sub) && _wireSame(part[sub], first[sub]);
        });
        if (everywhere) shared[sub as String] = first[sub];
      }
      if (shared.isEmpty) continue;
      defaults[key] = shared;
      for (final e in events) {
        final rest = <String, dynamic>{...(e[key] as Map).cast<String, dynamic>()}..removeWhere((k, _) => shared.containsKey(k));
        if (rest.isEmpty) {
          e.remove(key);
        } else {
          e[key] = rest;
        }
      }
    }
  }
  return {'events': events, 'defaults': defaults};
}

/// One entry of the `sizes` preference (PF-72): a size in one garment domain. At most 100 entries,
/// none twice. [domain] is shoes (or footwear), tops, bottoms, dresses or outerwear; [value] is the
/// size as written in its system (1 to 32 characters); [system] is us, uk, eu, fr, it, jp, au, intl,
/// alpha, cm, in or mondopoint (without one the catalog's or org's system is assumed); [scale] is
/// mens, womens, kids or unisex. [width] and [length] are kept, not compared.
class SizeEntry {
  const SizeEntry({
    required this.domain,
    required this.value,
    this.system,
    this.scale,
    this.width,
    this.length,
  });
  final String domain;
  final String value;
  final String? system;
  final String? scale;
  final String? width;
  final String? length;

  Map<String, Object?> toJson() => {
        'domain': domain,
        'value': value,
        if (system != null) 'system': system,
        if (scale != null) 'scale': scale,
        if (width != null) 'width': width,
        if (length != null) 'length': length,
      };
}

/// What the app knows about itself and the device, sent as the typed context (EV-21): `context.app`,
/// `os` and `device`, and the `surface` (ios, android, desktop or other). The operating system comes
/// from `dart:io` when [os] is null; the rest only when you give it, for example from
/// `package_info_plus` and `device_info_plus`. Never an identifier.
class HostInfo {
  const HostInfo({
    this.os,
    this.osVersion,
    this.deviceModel,
    this.deviceManufacturer,
    this.isTablet = false,
    this.appName,
    this.appVersion,
    this.appBuild,
    this.appNamespace,
    this.installSource,
  });

  /// ios, android, macos, windows or linux; null reads `Platform.operatingSystem`.
  final String? os;
  final String? osVersion;
  final String? deviceModel;
  final String? deviceManufacturer;
  final bool isTablet;
  final String? appName;
  final String? appVersion;
  final String? appBuild;

  /// The bundle id or package name.
  final String? appNamespace;

  /// Where the app was installed from, for example `app_store`, `play_store` or `testflight`.
  final String? installSource;
}

String? _platformOs() {
  try {
    return Platform.operatingSystem;
  } catch (_) {
    return null; // the web has no dart:io platform
  }
}

/// `context.surface`, `app`, `os` and `device` from [h]; the wire names are the proto Context's.
Map<String, Object?> _hostContext(HostInfo h) {
  final os = h.os ?? _platformOs();
  if (os == null) return {};
  final mobile = os == 'ios' || os == 'android';
  final app = {
    if (h.appName != null) 'name': h.appName,
    if (h.appVersion != null) 'version': h.appVersion,
    if (h.appBuild != null) 'build': h.appBuild,
    if (h.appNamespace != null) 'namespace': h.appNamespace,
    if (h.installSource != null) 'installSource': h.installSource,
  };
  const names = {'ios': 'iOS', 'android': 'Android', 'macos': 'macOS', 'windows': 'Windows', 'linux': 'Linux'};
  return {
    'surface': mobile ? os : (names.containsKey(os) ? 'desktop' : 'other'),
    if (app.isNotEmpty) 'app': app,
    'os': {'name': names[os] ?? os, if (h.osVersion != null) 'version': h.osVersion},
    'device': {
      if (h.deviceModel != null) 'model': h.deviceModel,
      if (h.deviceManufacturer != null) 'manufacturer': h.deviceManufacturer,
      'type': mobile ? (h.isTablet ? 'tablet' : 'mobile') : 'desktop',
    },
  };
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

/// Flags ruleset v2 (docs/flags.md); mirrors engine/crates/experiment `Flag`.
class Flag {
  Flag({
    required this.key,
    required this.enabled,
    required this.defaultVariant,
    required this.variants,
    this.audience,
    this.rolloutPct,
    this.type = 'string',
    this.rules = const [],
    this.environments = const [],
    this.startAt,
    this.endAt,
    this.epoch = 0,
  });

  factory Flag.fromJson(Map<String, dynamic> j) => Flag(
        key: j['key'] as String,
        enabled: j['enabled'] == true,
        defaultVariant: (j['default_variant'] as String?) ?? 'control',
        variants: [
          for (final v in (j['variants'] as List? ?? const []).cast<Map<String, dynamic>>())
            (key: v['key'] as String, weight: (v['weight'] as num? ?? 0).toDouble(), value: v['value']),
        ],
        audience: j['audience'] as String?,
        rolloutPct: (j['rollout_pct'] as num?)?.toDouble(),
        type: (j['type'] as String?) ?? 'string',
        rules: [
          for (final r in (j['rules'] as List? ?? const []).cast<Map<String, dynamic>>())
            FlagRule(
              conditions: [
                for (final c in (r['conditions'] as List? ?? const []).cast<Map<String, dynamic>>())
                  (attr: c['attr'] as String? ?? '', op: c['op'] as String? ?? '', value: c['value']),
              ],
              variant: r['variant'] as String?,
              rolloutPct: (r['rollout_pct'] as num?)?.toDouble(),
            ),
        ],
        environments: (j['environments'] as List? ?? const []).cast<String>(),
        startAt: j['start_at'] as String?,
        endAt: j['end_at'] as String?,
        epoch: (j['epoch'] as num?)?.toInt() ?? 0,
      );

  final String key;
  final bool enabled;
  final String defaultVariant;

  /// `value`: typed payload (String, num, bool, List or Map); null = the variant key.
  final List<({String key, double weight, Object? value})> variants;
  final String? audience;
  final double? rolloutPct;
  final String type;
  final List<FlagRule> rules;
  final List<String> environments;
  final String? startAt;
  final String? endAt;

  /// AJ-83: raised each time an experiment on the flag starts or resumes; part of the exposure memory's key.
  final int epoch;
}

/// All conditions must match (`attr`: audience, environment, subject or trait.<name>); then
/// [variant] for everyone, else a [rolloutPct] weighted split.
class FlagRule {
  const FlagRule({this.conditions = const [], this.variant, this.rolloutPct});
  final List<({String attr, String op, Object? value})> conditions;
  final String? variant;
  final double? rolloutPct;
}

/// [exposure] is true only for a random assignment: one `$exposure` event is due.
typedef FlagDecision = ({String variant, Object? value, bool exposure});

bool _same(Object? a, Object? b) => a is num && b is num ? a.toDouble() == b.toDouble() : a == b;

/// RFC 3339 to Unix ms; null when malformed (the bound is then ignored, like the engine).
int? _parseMs(String? s) => s == null || s.isEmpty ? null : DateTime.tryParse(s)?.millisecondsSinceEpoch;

/// One targeting condition; a missing attribute only satisfies the negative operators.
bool _matches(({String attr, String op, Object? value}) c,
    {required String subject,
    List<String> segments = const [],
    Map<String, Object?> traits = const {},
    String? environment}) {
  final Object? actual = switch (c.attr) {
    'audience' => segments,
    'environment' => environment,
    'subject' => subject,
    final a when a.startsWith('trait.') => traits[a.substring(6)],
    _ => null,
  };
  final want = c.value;
  final list = want is List ? want : [want];
  bool anyIn(Object? a) => (a is List ? a : [a]).any((x) => list.any((w) => _same(x, w)));
  int? cmp(Object? a) {
    if (a is num && want is num) return a.toDouble().compareTo(want.toDouble());
    if (a is String && want is String) return a.compareTo(want);
    return null;
  }

  switch (c.op) {
    case 'exists':
    case 'known':
      return actual != null;
    case 'not_exists':
    case 'unknown':
      return actual == null;
    case 'not_in':
    case 'neq':
      return actual == null || !anyIn(actual);
  }
  if (actual == null) return false;
  final o = cmp(actual);
  return switch (c.op) {
    'in' || 'eq' => anyIn(actual),
    'gt' => o != null && o > 0,
    'gte' => o != null && o >= 0,
    'lt' => o != null && o < 0,
    'lte' => o != null && o <= 0,
    'contains' when actual is String => want is String && actual.contains(want),
    'contains' when actual is List => actual.any((x) => _same(x, want)),
    _ => false,
  };
}

/// Pure local evaluation of ruleset v2; mirrors the engine so server and SDK agree. [subject]:
/// the account id once known (sticky across devices), else the anonymous id. [now]: Unix ms for
/// the schedule check (null skips it).
FlagDecision evaluateWith(Flag f,
    {required String subject,
    bool personalization = true,
    List<String> segments = const [],
    Map<String, Object?> traits = const {},
    String? environment,
    int? now}) {
  FlagDecision decide(String k, bool exposure) {
    Object? v;
    for (final x in f.variants) {
      if (x.key == k) v = x.value;
    }
    return (variant: k, value: v ?? k, exposure: exposure);
  }

  final def = decide(f.defaultVariant, false);
  final total = f.variants.fold<double>(0, (s, v) => s + v.weight);
  if (!personalization || !f.enabled || total == 0 || subject.isEmpty) return def;
  if (f.environments.isNotEmpty && !f.environments.contains(environment)) return def;
  if (now != null) {
    final start = _parseMs(f.startAt), end = _parseMs(f.endAt);
    if ((start != null && now < start) || (end != null && now >= end)) return def;
  }
  FlagDecision split(double pct) {
    if (bucket('rollout', f.key, subject) * 100 >= pct.clamp(0, 100)) return def;
    var at = bucket('variant', f.key, subject) * total;
    for (final v in f.variants) {
      if (at < v.weight) return decide(v.key, true);
      at -= v.weight;
    }
    return def;
  }

  for (final r in f.rules) {
    final hit = r.conditions.every((c) => _matches(c,
        subject: subject, segments: segments, traits: traits, environment: environment));
    if (!hit) continue;
    final v = r.variant;
    return v != null ? decide(v, false) : split(r.rolloutPct ?? 100);
  }
  final a = f.audience;
  if (a != null && a.isNotEmpty && !segments.contains(a)) return def;
  return split(f.rolloutPct ?? 100);
}

/// v1 signature kept for callers: no traits, environment or clock.
({String variant, bool exposure}) evaluate(Flag f, String subject, [List<String> segments = const []]) {
  final d = evaluateWith(f, subject: subject, segments: segments);
  return (variant: d.variant, exposure: d.exposure);
}

/// 'affinity:*' style glob: '*' matches any run of characters.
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
  BivrothaException(this.status, [this.code]);
  final int status;

  /// The edge's error code when it sent one, e.g. 403 `server_only` (a public key named a known user).
  final String? code;
  @override
  String toString() => 'BivrothaException: status $status${code == null ? '' : ' $code'}';
}

/// A 429 `quota_exceeded` (OP-45): the plan's quota is used up until [resetsAt]. It is never retried,
/// even when an older server's body lacks `retryable: false`.
class QuotaExceededException extends BivrothaException {
  QuotaExceededException(int status, {this.meter, this.scope, this.limit, this.used, this.resetsAt, this.upgradeUrl})
      : super(status, 'quota_exceeded');
  final String? meter;

  /// `plan` or `dev_allowance`.
  final String? scope;
  final int? limit;
  final int? used;

  /// RFC 3339 time the quota is back.
  final String? resetsAt;
  final String? upgradeUrl;
  bool get retryable => false;
}

/// The quota error for a 429 `quota_exceeded` answer, else null.
QuotaExceededException? _quotaOf(int status, String body) {
  if (status != 429) return null;
  try {
    final m = jsonDecode(body);
    if (m is! Map || m['error'] != 'quota_exceeded') return null;
    String? str(String k) => m[k] is String ? m[k] as String : null;
    int? num_(String k) => m[k] is num ? (m[k] as num).toInt() : null;
    return QuotaExceededException(status,
        meter: str('meter'), scope: str('scope'), limit: num_('limit'), used: num_('used'),
        resetsAt: str('resetsAt'), upgradeUrl: str('upgradeUrl'));
  } catch (_) {
    return null; // not JSON
  }
}

/// Puts the app id (the app's bundle id or package name) on every request in `X-Bivrotha-App`
/// (EV-70), so a public source that lists app ids accepts the app. Pass `appId` to [Bivrotha].
class _AppClient extends http.BaseClient {
  _AppClient(this._inner, this._appId);
  final http.Client _inner;
  final String? _appId;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final id = _appId;
    if (id != null && id.isNotEmpty) request.headers['X-Bivrotha-App'] = id;
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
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
    this.maxAccountsPerDevice = 3,
    http.Client? client,
    int Function()? now,
    String? appId,
    this.traceparent,
    this.sessionId,
    this.sessionTimeoutMs = 30 * 60000,
    this.host = const HostInfo(),
    this.visitorTokenProvider,
    this.autoLifecycle = true,
  })  : endpoint = endpoint.replaceAll(RegExp(r'/$'), ''),
        _client = _AppClient(client ?? http.Client(), appId),
        _now = now ?? (() => DateTime.now().millisecondsSinceEpoch) {
    // Credential kind by prefix (DX-11): never print the key.
    if (propertyKey.startsWith('bvk_') || propertyKey.startsWith('bvpat_')) {
      throw BivrothaException(0, 'secret_key_in_client'); // a secret key was passed to a client SDK: use the public bvp_ key and rotate it
    }
    if (!propertyKey.startsWith('bvp_')) {
      developer.log('propertyKey should start with bvp_', name: 'bivrotha', level: 900);
    }
  }

  final String propertyKey;
  final String endpoint;
  final Storage storage;
  final int batchSize;
  final int maxQueue;
  final String? locale;

  /// Returns the W3C `traceparent` (`00-<trace id>-<parent id>-<flags>`) for the event being tracked,
  /// for example from your tracer's active span, or null for none (DX-107). Called once per event;
  /// an invalid value, or one that throws, is not sent. [trackWith] takes one per event instead.
  final String? Function()? traceparent;

  /// Hands in the host app's own session id; the SDK then makes none, rolls none and sends it as
  /// `context.sessionId` (EV-22).
  final String Function()? sessionId;

  /// Inactivity after which events get a new `context.sessionId`. The property's
  /// `sessionTimeoutSeconds` in GET /v1/sdk-config wins, so the app rolls ids on the rule the engine
  /// counts sessions by.
  final int sessionTimeoutMs;

  /// The app, OS and device, sent as the typed context (EV-21). Fill `appVersion` and `appBuild`
  /// from `package_info_plus`: [trackInstallOrUpdate] compares them with the last start.
  final HostInfo host;

  /// App life-cycle events the SDK sends itself (EV-48): with `BivrothaLifecycle(bvr)` on a Flutter
  /// app, `app_installed` / `app_updated`, the cold `app_opened`, a warm one on each resume and
  /// `app_backgrounded`. False leaves them to your own `track` calls.
  final bool autoLifecycle;

  /// Shared-device protection (ID-4): at most this many accounts are linked to one anonymous id;
  /// an account beyond the cap gets a fresh anonymous id first. 0 = no cap. A remote
  /// `maxAccountsPerDevice` in GET /v1/sdk-config wins.
  final int maxAccountsPerDevice;
  final http.Client _client;
  final int Function() _now;
  int _quotaUntil = 0; // the last send met quota_exceeded: nothing goes out before this (ms since epoch)
  bool _quotaWarned = false;

  /// Write proof (EV-23): returns the visitor token your backend minted for this anonymous id, or null.
  final FutureOr<String?> Function(String anonymousId)? visitorTokenProvider;
  String? _providedToken;

  ConsentStatus _status = ConsentStatus.unknown;
  bool _personalization = false;
  List<Map<String, dynamic>> _mem = [];
  String _anon = uuidv7();
  String? _accountId;
  String? _visitorToken;

  /// Sets the visitor token (PRO-6) your server minted for this app's anonymous id with
  /// POST /v1/visitor-tokens. It is sent as X-Bivrotha-Visitor on profile, preference, feature, lookalike
  /// calls; the edge refuses those calls from a public key without one. Null clears it.
  void setVisitorToken(String? token) => _visitorToken = token;

  Map<String, String> get _visitorHeaders =>
      _visitorToken == null ? const {} : {'X-Bivrotha-Visitor': _visitorToken!};
  String? _screen;
  String _sid = '';
  int _sidAt = 0;
  Map<String, String>? _landing;
  String? _network;
  Map<String, Object?>? _metrics;
  bool _sending = false;
  Future<void> _chain = Future.value();
  Future<Map<String, Flag>>? _flags;
  final Set<String> _exposed = {};
  String? _flagEnv;
  String? _groupId;
  Map<String, dynamic> _cfg = const {};

  /// The last remote config fetched by [refreshConfig].
  Map<String, dynamic> get config => _cfg;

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
      await _storeVersion();
      final pending = _mem;
      _mem = [];
      await _serial(() async => _save([...await _load(), ...pending]));
      await flush();
    } else if (s != ConsentStatus.granted && was == ConsentStatus.granted) {
      _mem = [];
      _personalization = false;
      _flags = null;
      _sid = '';
      _landing = null;
      await storage.removeItem(_qkey);
      await storage.removeItem(_akey);
      await storage.removeItem(_pkey);
      await storage.removeItem(_ackey);
      await storage.removeItem(_vkey);
      await storage.removeItem(_bkey);
      _pendingVersion = null;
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

  /// The connection type events carry as `context.network.type`: wifi, cellular, ethernet, offline
  /// or other; null for not known (the Flutter layer has no connectivity probe, feed it from
  /// `connectivity_plus`).
  void setNetworkType(String? type) =>
      _network = const {'wifi', 'cellular', 'ethernet', 'offline'}.contains(type) ? type : (type == null ? null : 'other');

  /// The screen size, sent as `context.screen` (width and height in logical pixels, density = pixel ratio).
  void setScreenMetrics(int width, int height, double density) =>
      _metrics = {'width': width, 'height': height, 'density': density};

  /// The campaign of a deep link or install referrer (the `utm_*` of [attributionFromUri]), sent as
  /// `context.campaign` until the session rolls. A later link replaces it.
  void setCampaign(Map<String, Object?> attrs) {
    final c = <String, String>{};
    for (final (to, from) in const [
      ('source', 'utm_source'),
      ('medium', 'utm_medium'),
      ('name', 'utm_campaign'),
      ('term', 'utm_term'),
      ('content', 'utm_content'),
    ]) {
      final v = attrs[from];
      if (v is String && v.isNotEmpty) c[to] = v.length > 128 ? v.substring(0, 128) : v;
    }
    if (c.isNotEmpty) _landing = c;
  }

  /// Records the device push token (FCM or APNs) so journeys can reach this install; sent only after consent.
  Future<void> setPushToken(String token, {String provider = 'fcm'}) {
    _lastPush = (token, provider);
    return track(r'$push_token', {'provider': provider, 'token': token});
  }

  (String, String)? _lastPush;

  /// Switches the token last given to setPushToken off (false) or on (true); the token is kept. Nothing is sent before a token was registered.
  Future<void> setPushSubscribed(bool subscribed) {
    final last = _lastPush;
    if (last == null) return Future.value();
    return track(r'$push_token', {'provider': last.$2, 'token': last.$1, 'subscribed': subscribed});
  }

  /// Reports push_opened from the notification's data map (the keys Bivrotha put there). Completes false, sending nothing, for a notification Bivrotha did not send.
  Future<bool> trackPushOpened(Map<String, Object?> data) async {
    final id = data['bivrotha_message_id'];
    if (id is! String) return false;
    final a = <String, Object?>{'message_id': id};
    if (data['journey_id'] is String) a['journey_id'] = data['journey_id'];
    if (data['step'] is String) a['step'] = data['step'];
    await track('push_opened', a);
    return true;
  }

  /// The notification's data map in the shapes the push libraries hand over: the first map that holds `bivrotha_message_id`.
  static Map<Object?, Object?>? _pushData(Object? p) {
    final queue = <Object?>[p];
    for (var i = 0; i < queue.length && i < 64; i++) { // each map queues six slots, null or not: 8 stopped before content.data
      final m = queue[i];
      if (m is! Map) continue;
      if (m['bivrotha_message_id'] is String) return m;
      for (final k in const ['data', 'userInfo', 'response', 'notification', 'request', 'content']) {
        queue.add(m[k]);
      }
    }
    return null;
  }

  static Map<String, Object?> _pushAttrs(Map<Object?, Object?> d) => {
        'message_id': d['bivrotha_message_id'],
        for (final k in const ['campaign_id', 'journey_id'])
          if (d[k] is String && (d[k] as String).isNotEmpty) k: d[k],
      };

  /// Reports that a notification reached the device: push_received with the message, campaign and
  /// journey ids Bivrotha put in its data (channel: push). Pass the message's data map (or a map holding
  /// it). Completes false, sending nothing, for a notification Bivrotha did not send.
  Future<bool> pushReceived(Object? payload) async {
    final d = _pushData(payload);
    if (d == null) return false;
    await track('push_received', {..._pushAttrs(d), 'channel': 'push'});
    return true;
  }

  /// Reports that the person opened the app from a notification: push_opened with the message,
  /// campaign and journey ids (and [action] when one of its buttons was pressed), then app_opened
  /// with from: push. Completes false, sending nothing, for a notification Bivrotha did not send.
  Future<bool> pushOpened(Object? payload, {String? action}) async {
    final d = _pushData(payload);
    if (d == null) return false;
    await track('push_opened', {..._pushAttrs(d), if (action != null && action.isNotEmpty) 'action': action});
    await track('app_opened', {'from': 'push'});
    return true;
  }

  (String, String)? _pendingVersion;

  /// First start of this install -> app_installed; a different version or build than the last start
  /// -> app_updated {previous_version, previous_build}. [version] and [build] default to
  /// `host.appVersion` and `host.appBuild`; they are kept in [storage] once consent is granted (until
  /// then in memory). Says nothing when the app has no version.
  Future<void> trackInstallOrUpdate({String? version, String? build}) async {
    final ver = version ?? host.appVersion ?? '';
    final bld = build ?? host.appBuild ?? '';
    if (ver.isEmpty && bld.isEmpty) return;
    final lastV = await storage.getItem(_vkey);
    final lastB = await storage.getItem(_bkey);
    if (lastV == null && lastB == null) {
      await track('app_installed');
    } else if ((lastV ?? '') != ver || (lastB ?? '') != bld) {
      await track('app_updated', {
        if (lastV != null && lastV.isNotEmpty) 'previous_version': lastV,
        if (lastB != null && lastB.isNotEmpty) 'previous_build': lastB,
      });
    }
    _pendingVersion = (ver, bld);
    await _storeVersion();
  }

  Future<void> _storeVersion() async {
    final p = _pendingVersion;
    if (p == null || _status != ConsentStatus.granted) return;
    _pendingVersion = null;
    await storage.setItem(_vkey, p.$1);
    await storage.setItem(_bkey, p.$2);
  }

  /// Tracks deep_link_opened with utm_* attribution; the rest of the query is never sent.
  Future<void> openUri(Uri uri) {
    final a = attributionFromUri(uri);
    setCampaign(a);
    return track('deep_link_opened', a);
  }

  bool get _canPersonalize => _status == ConsentStatus.granted && _personalization;

  /// Flag decision for [key], evaluated locally (ruleset v2: ordered rules, typed values,
  /// schedule, environment). Bucketed by the account id once identified, so the variant follows
  /// the person across devices (FLG-3). Fails closed to [fallback] without personalization consent.
  Future<FlagDecision> decision(String key,
      {List<String> segments = const [],
      Map<String, Object?> traits = const {},
      String fallback = 'control'}) async {
    final FlagDecision miss = (variant: fallback, value: fallback, exposure: false);
    if (!_canPersonalize) return miss;
    Map<String, Flag> flags;
    try {
      flags = await (_flags ??= _loadFlags());
    } catch (_) {
      _flags = null;
      return miss; // a flag read must never crash the app
    }
    final f = flags[key];
    if (f == null) return miss;
    final subject = subjectId;
    final d = evaluateWith(f,
        subject: subject,
        segments: segments,
        traits: traits,
        environment: _flagEnv,
        now: DateTime.now().millisecondsSinceEpoch);
    if (d.exposure && _exposed.add('$key\u0000${d.variant}\u0000$subject\u0000${f.epoch}')) {
      await track(r'$exposure', {'flag': key, 'variant': d.variant});
    }
    return d;
  }

  /// Variant key for [key]; see [decision].
  Future<String> variant(String key,
          {List<String> segments = const [],
          Map<String, Object?> traits = const {},
          String fallback = 'control'}) async =>
      (await decision(key, segments: segments, traits: traits, fallback: fallback)).variant;

  /// Typed value (FLG-5): [fallback] without consent, for an unknown flag or another type.
  Future<T> value<T>(String key, T fallback,
      {List<String> segments = const [], Map<String, Object?> traits = const {}}) async {
    const miss = '\u0000miss';
    final d = await decision(key, segments: segments, traits: traits, fallback: miss);
    final v = d.variant == miss ? null : d.value;
    if (v is T) return v;
    // JSON numbers decode as int or double; accept either for a num fallback.
    if (v is num && fallback is double) return v.toDouble() as T;
    if (v is num && fallback is int && v == v.roundToDouble()) return v.toInt() as T;
    return fallback;
  }

  /// Re-reads the flag document on the next [variant] call.
  void refreshFlags() => _flags = null;

  Future<Map<String, Flag>> _loadFlags() async {
    final res = await _client.get(Uri.parse('$endpoint${Routes.flags}?k=${Uri.encodeQueryComponent(propertyKey)}'));
    if (res.statusCode < 200 || res.statusCode >= 300) throw BivrothaException(res.statusCode);
    final doc = jsonDecode(res.body) as Map<String, dynamic>;
    _flagEnv = doc['environment'] as String?;
    final list = doc['flags'] as List? ?? const [];
    return {for (final j in list.cast<Map<String, dynamic>>()) j['key'] as String: Flag.fromJson(j)};
  }

  /// Profile features matching any glob (e.g. 'affinity:*'); empty without personalization consent.
  Future<Map<String, double>> features(List<String> patterns) async {
    if (!_canPersonalize) return {};
    final res = await _client.get(Uri.parse('$endpoint/v1/profiles/${Uri.encodeComponent(subjectId)}/features'
        '?k=${Uri.encodeQueryComponent(propertyKey)}&purpose=personalization'
        '${patterns.map((p) => '&keys=${Uri.encodeQueryComponent(p)}').join()}'),
        headers: _visitorHeaders);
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
  Future<Recommendations> recommendations(RecommendRequest q) async {
    if (_status != ConsentStatus.granted) {
      return const Recommendations(fallback: 'no_consent', personalized: false, items: []);
    }
    final res = await _client.post(
      Uri.parse('$endpoint${Routes.recommend}?k=${Uri.encodeQueryComponent(propertyKey)}'),
      headers: {'content-type': 'application/json'},
      // a cursor continues its list: the person is the one it was issued for
      body: jsonEncode(q.toJson(subject: _personalization && q.cursor == null ? subjectId : null)),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) throw BivrothaException(res.statusCode);
    return Recommendations.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  /// Pages through one ranked list (RC-50): sends [q] with `paging: true`, then each page's `nextCursor`
  /// (with `limit` and `fields`), and yields every page until the last. `limit` (1 to 100) is the page
  /// size, so a list reaches up to 1000 items.
  Stream<Recommendations> recommendationPages([RecommendRequest q = const RecommendRequest()]) async* {
    var page = await recommendations(q.copyWith(paging: true, cursor: ''));
    yield page;
    while (page.nextCursor != null) {
      page = await recommendations(RecommendRequest(cursor: page.nextCursor, limit: q.limit, fields: q.fields));
      yield page;
    }
  }

  /// The old name of [recommendations].
  @Deprecated('Use recommendations(q).')
  Future<Recommendations> recommendWith(RecommendRequest q) => recommendations(q);

  /// What users like this one went on to do (POST /v1/lookalike, docs/lookalikes.md): aggregates
  /// over at least 50 similar past users, never ids. [context] is the first request and session
  /// (referrer, utm, userAgent, landingUrl, localHour, events); [options] may hold subject, consent,
  /// scope, outcomes and explain. Nothing is attached for you: without subject and consent this is
  /// an anonymous, context-only query.
  Future<Map<String, dynamic>> lookalike([Map<String, Object?>? context, Map<String, Object?> options = const {}]) =>
      _postJson(Routes.lookalike, {...options, 'context': context});

  /// Similarity to a seed (segment, audience, list, `best_customers`): score, percentile.
  Future<Map<String, dynamic>> lookalikeScore(String seed, [Map<String, Object?> options = const {}]) {
    if (seed.isEmpty) throw ArgumentError.value(seed, 'seed', 'required');
    return _postJson(Routes.lookalikeScore, {'seed': seed, ...options});
  }

  /// App-to-web handoff: [forUrl] with a handoff token (`_bvh`) added, for a link the app opens in the
  /// browser. Returns [forUrl] unchanged without analytics consent, when the edge refuses (the host is not
  /// a property with handoff on) or does not answer, so a link always works.
  Future<String> handoffToken(String forUrl) async {
    final u = Uri.tryParse(forUrl);
    if (_status != ConsentStatus.granted ||
        u == null ||
        !(u.scheme == 'https' || u.scheme == 'http') ||
        u.host.isEmpty) {
      return forUrl;
    }
    try {
      final j = await _postJson(Routes.handoffIssue, {'subject': subjectId, 'audience': u.origin});
      final token = j['token'];
      if (token is! String) return forUrl;
      return u.replace(queryParameters: {...u.queryParameters, '_bvh': token}).toString();
    } catch (_) {
      return forUrl;
    }
  }

  /// Redeems the token of a link that opened the app: `networkId`, `sameOrg`, and `sourcePropertyId` and
  /// `subject` when `sameOrg`. Null when the link carries none, there is no consent, or the edge refuses.
  Future<Map<String, Object>?> redeemHandoff(String url) async {
    final token = Uri.tryParse(url)?.queryParameters['_bvh'];
    if (token == null || _status != ConsentStatus.granted) return null;
    try {
      final j = await _postJson(Routes.handoffRedeem, {'token': token, 'subject': subjectId});
      final nid = j['network_id'];
      if (nid is! String) return null;
      return {
        'networkId': nid,
        'sameOrg': j['same_org'] == true,
        if (j['source_property_id'] is String) 'sourcePropertyId': j['source_property_id'] as String,
        if (j['subject'] is String) 'subject': j['subject'] as String,
      };
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> _postJson(String route, Map<String, Object?> fields) async {
    final res = await _client.post(
      Uri.parse('$endpoint$route?k=${Uri.encodeQueryComponent(propertyKey)}'),
      headers: {..._visitorHeaders, 'content-type': 'application/json'},
      body: jsonEncode({...fields}..removeWhere((_, v) => v == null)),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String? code;
      try {
        final e = (jsonDecode(res.body) as Map<String, dynamic>)['error'];
        if (e is String) code = e;
      } catch (_) {} // not JSON: status only
      throw _quotaOf(res.statusCode, res.body) ?? BivrothaException(res.statusCode, code);
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// Re-ranks candidate item ids for this user (`candidateIds` mode); empty without personalization.
  /// Returns `recommendations(...).items`: use [recommendations] for `recId`, `strategy`, `variant`,
  /// `fallback`, `personalized` and `removed`.
  Future<List<RecItem>> recommend(List<String> candidateIds, {int limit = 6}) async {
    if (!_canPersonalize) return [];
    final recs = await recommendations(RecommendRequest(candidateIds: candidateIds, limit: limit));
    return recs.items;
  }

  Future<void> track(String name, [Map<String, Object?> attrs = const {}]) => trackWith(name, attrs: attrs);

  /// [track] with per-event options: [traceparent] is the W3C trace context of this event (it wins
  /// over the client's `traceparent` function; an invalid one is not sent).
  Future<void> trackWith(String name, {Map<String, Object?> attrs = const {}, String? traceparent}) async {
    if (_status == ConsentStatus.denied) return;
    if (_cfg['enabled'] == false) return; // remote kill switch: not even held
    final e = _make(name, attrs, traceparent);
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
    if (accountId != _accountId) await _deviceAccount(accountId);
    _accountId = accountId;
    await track('identify');
  }

  /// Accounts linked to this device; past the cap the device gets a fresh anonymous id (ID-4).
  Future<void> _deviceAccount(String id) async {
    final granted = _status == ConsentStatus.granted;
    var list = <String>[];
    try {
      final saved = granted ? jsonDecode(await storage.getItem(_ackey) ?? '[]') : const [];
      if (saved is List) list = saved.whereType<String>().toList();
    } catch (_) {
      // corrupt: start over
    }
    if (list.contains(id)) return;
    final cap = (_cfg['maxAccountsPerDevice'] as num?)?.toInt() ?? maxAccountsPerDevice;
    if (cap > 0 && list.length >= cap) {
      _anon = uuidv7();
      _flags = null;
      _exposed.clear();
      if (granted) await storage.setItem(_akey, _anon);
      list = list.sublist(list.length - cap + 1); // forget the oldest so the list stays at the cap
    }
    list.add(id);
    if (granted) await storage.setItem(_ackey, jsonEncode(list));
  }

  /// Links a previous id (for example the pre-login anonymous id) to the current subject.
  Future<void> alias(String previousId) => track('alias', {'previousId': previousId});

  /// Associates the user with a group (company, store, team); later events carry `$group_id`.
  Future<void> group(String id, [Map<String, Object?> traits = const {}]) {
    _groupId = id;
    return track('group', {...traits, 'groupId': id});
  }

  /// Fetches the property's remote SDK config (GET /v1/sdk-config). `enabled: false` is the kill
  /// switch: the queue is purged and nothing is tracked until a later config re-enables it.
  Future<Map<String, dynamic>> refreshConfig() async {
    final res = await _client
        .get(Uri.parse('$endpoint${Routes.sdkConfig}?k=${Uri.encodeQueryComponent(propertyKey)}'));
    if (res.statusCode < 200 || res.statusCode >= 300) throw BivrothaException(res.statusCode);
    final j = jsonDecode(res.body);
    _cfg = j is Map<String, dynamic> ? j : const {};
    if (_cfg['enabled'] == false) {
      _mem = [];
      await _serial(() => storage.removeItem(_qkey));
    }
    return _cfg;
  }

  /// The user's profile document (GET /v1/profiles/{subject}): only granted purposes, never
  /// identifiers. Null without personalization consent.
  Future<Map<String, dynamic>?> profile(
      {List<String> include = const [], List<String> keys = const [], bool explain = false}) async {
    if (!_canPersonalize) return null;
    final q = {
      'k': propertyKey,
      'purpose': 'personalization',
      if (include.isNotEmpty) 'include': include.join(','),
      if (keys.isNotEmpty) 'keys': keys.join(','),
      if (explain) 'explain': '1',
    };
    final res = await _client.get(Uri.parse('$endpoint/v1/profiles/${Uri.encodeComponent(subjectId)}')
        .replace(queryParameters: q), headers: _visitorHeaders);
    if (res.statusCode < 200 || res.statusCode >= 300) throw BivrothaException(res.statusCode);
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  /// The user's stated preferences. Only analytics consent (a stable id) is needed: a person can
  /// always see what they told us. Null before consent.
  Future<Map<String, dynamic>?> getPreferences() => _prefs('GET');

  /// Sets preferences; a null value clears one key.
  Future<Map<String, dynamic>?> setPreferences(Map<String, Object?> values) =>
      _prefs('PUT', {'values': values});

  /// Sets the `sizes` preference: the person's sizes per garment domain and sizing system.
  Future<Map<String, dynamic>?> setSizes(List<SizeEntry> sizes) =>
      setPreferences({'sizes': [for (final s in sizes) s.toJson()]});

  /// The visitor's saved searches (MK-43): standing queries that alert them to new and back-in-stock
  /// items, oldest first. Empty before consent.
  Future<List<Map<String, dynamic>>> savedSearches() async =>
      ((await _prefs('GET', null, 'standing-queries'))?['queries'] as List? ?? const [])
          .cast<Map<String, dynamic>>();

  /// Saves a search (creates or replaces [id]): `catalog`, `query`, `filters`, `alerts` (instant,
  /// daily or never); a text or at least one filter.
  Future<Map<String, dynamic>?> saveSearch(String id, Map<String, Object?> search) =>
      _prefs('PUT', search, 'standing-queries/${Uri.encodeComponent(id)}');

  /// Removes a saved search and the alerts it had not yet sent.
  Future<Map<String, dynamic>?> removeSearch(String id) =>
      _prefs('DELETE', null, 'standing-queries/${Uri.encodeComponent(id)}');

  /// Clears every stated preference.
  Future<Map<String, dynamic>?> clearPreferences() => _prefs('DELETE');

  /// Native in-app channel: unread journey messages, newest first. Sending already required the
  /// journey's consent purpose, so reading needs only consent (a stable id). Empty before consent.
  Future<List<Map<String, dynamic>>> messages({int? limit}) async {
    if (_status != ConsentStatus.granted) return const [];
    final res = await _client.get(
        Uri.parse('$endpoint${_msgPath()}?k=${Uri.encodeQueryComponent(propertyKey)}'
            '${limit != null ? '&limit=$limit' : ''}'),
        headers: _visitorHeaders);
    if (res.statusCode < 200 || res.statusCode >= 300) throw BivrothaException(res.statusCode);
    return ((jsonDecode(res.body) as Map<String, dynamic>)['messages'] as List? ?? const [])
        .cast<Map<String, dynamic>>();
  }

  /// Marks messages read once shown or dismissed; returns how many changed.
  Future<int> markRead(List<String> ids) async {
    if (_status != ConsentStatus.granted || ids.isEmpty) return 0;
    final res = await _client.post(
        Uri.parse('$endpoint${_msgPath()}/read?k=${Uri.encodeQueryComponent(propertyKey)}'),
        headers: {..._visitorHeaders, 'content-type': 'application/json'},
        body: jsonEncode({'ids': ids.take(100).toList()}));
    if (res.statusCode < 200 || res.statusCode >= 300) throw BivrothaException(res.statusCode);
    return ((jsonDecode(res.body) as Map<String, dynamic>)['read'] as num? ?? 0).toInt();
  }

  String _msgPath() => Routes.messages.replaceFirst('{subject}', Uri.encodeComponent(subjectId));

  Future<Map<String, dynamic>?> _prefs(String method, [Object? body, String tail = 'preferences']) async {
    if (_status != ConsentStatus.granted) return null;
    final req = http.Request(
        method,
        Uri.parse('$endpoint/v1/profiles/${Uri.encodeComponent(subjectId)}/$tail'
            '?k=${Uri.encodeQueryComponent(propertyKey)}'));
    req.headers.addAll(_visitorHeaders);
    if (body != null) {
      req.headers['content-type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    final res = await http.Response.fromStream(await _client.send(req));
    if (res.statusCode < 200 || res.statusCode >= 300) throw BivrothaException(res.statusCode);
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<void> reset() async {
    _accountId = null;
    _groupId = null;
    _anon = uuidv7();
    _sid = '';
    _landing = null;
    _mem = [];
    _flags = null;
    _exposed.clear();
    await storage.removeItem(_qkey);
    if (_status == ConsentStatus.granted) await storage.setItem(_akey, _anon);
  }

  /// Sends queued batches until empty or a transient failure; at-least-once, eventId dedupes.
  Future<void> flush() async {
    if (_status != ConsentStatus.granted || _sending || _now() < _quotaUntil) return;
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
        final quota = _quotaOf(res.statusCode, res.body);
        if (quota != null) {
          // OP-45: keep the queue, send nothing until resetsAt (one flush after it goes out)
          final at = DateTime.tryParse(quota.resetsAt ?? '')?.millisecondsSinceEpoch;
          if (at != null && at > _now()) _quotaUntil = at;
          if (!_quotaWarned) {
            _quotaWarned = true;
            developer.log("the plan's quota is used up; events are kept and sending stops until the quota resets",
                name: 'bivrotha', level: 900);
          }
          return;
        }
        final c = res.statusCode;
        final ok = c >= 200 && c < 300;
        // The body's own answer (retryable) decides; an older edge sends none, then the status does.
        // a refusal of the write proof keeps the events for the next flush (EV-23)
        final permanent = c >= 400 && !_retryable(c, res.body) && !_visitorRefused(res);
        if (!ok && !permanent) return;
        await _serial(() async => _save((await _load()).skip(batch.length).toList()));
      }
    } finally {
      _sending = false;
    }
  }

  /// Whether a failed batch can succeed later: the body's `retryable`, else 408, 429 and 5xx.
  bool _retryable(int status, String body) {
    try {
      final r = (jsonDecode(body) as Map)['retryable'];
      if (r is bool) return r;
    } catch (_) {
      // not JSON (a proxy's page): the status decides
    }
    return status == 408 || status == 429 || status >= 500;
  }

  List<Map<String, dynamic>> _tail(List<Map<String, dynamic>> q) =>
      q.length > maxQueue ? q.sublist(q.length - maxQueue) : q;

  // sentAt is the clock now, as the batch leaves: never when an event was queued (EV-20).
  Future<http.Response> _post(List<Map<String, dynamic>> events) async {
    final body = jsonEncode(toWireBatch(
        events, DateTime.fromMillisecondsSinceEpoch(_now(), isUtc: true).toIso8601String()));
    Future<http.Response> send(bool renew) async {
      final token = visitorTokenProvider == null ? null : await _providerToken(renew);
      return _client.post(
        Uri.parse('$endpoint${Routes.batch}?k=${Uri.encodeQueryComponent(propertyKey)}'),
        headers: {'content-type': 'application/json', if (token != null) 'X-Bivrotha-Visitor': token},
        body: body,
      );
    }

    final first = await send(false);
    // Write proof (EV-23): on visitor_token_required / _invalid ask for a new token, send the batch once more.
    return _visitorRefused(first) ? await send(true) : first;
  }

  /// The cached provider token until it expires (`v1.<expiry epoch seconds>.<sig>`), else a new one.
  Future<String?> _providerToken(bool renew) async {
    final cached = _providedToken;
    final exp = cached == null ? 0 : (double.tryParse(cached.split('.').elementAtOrNull(1) ?? '') ?? 0);
    if (!renew && cached != null && exp * 1000 > _now()) return cached;
    return _providedToken = await visitorTokenProvider!(_anon);
  }

  bool _visitorRefused(http.Response r) {
    if (visitorTokenProvider == null || (r.statusCode != 401 && r.statusCode != 403)) return false;
    try {
      final e = (jsonDecode(r.body) as Map)['error'];
      return e == 'visitor_token_required' || e == 'visitor_token_invalid';
    } catch (_) {
      return false;
    }
  }

  Future<List<Map<String, dynamic>>> _load() async {
    try {
      return (jsonDecode(await storage.getItem(_qkey) ?? '[]') as List)
          .cast<Map<String, dynamic>>();
    } catch (_) {
      return [];
    }
  }

  Future<void> _save(List<Map<String, dynamic>> q) => storage.setItem(_qkey, jsonEncode(q));

  /// The session id events carry: the host app's own when `sessionId` is given, else a new one after
  /// the property's timeout (sdk-config `sessionTimeoutSeconds`) or [sessionTimeoutMs] without an event.
  /// Held in memory: an app restart starts a session (shortcut: not persisted across restarts).
  String _touchSession(int now) {
    final own = sessionId;
    if (own != null) return own();
    final secs = (_cfg['sessionTimeoutSeconds'] as num?)?.toInt() ?? 0;
    final timeout = secs > 0 ? secs * 1000 : sessionTimeoutMs;
    if (_sid.isEmpty || now - _sidAt > timeout) {
      // a campaign set before the first event belongs to this first session; only a roll ends one
      if (_sid.isNotEmpty) _landing = null;
      _sid = uuidv7(now);
    }
    _sidAt = now;
    return _sid;
  }

  /// The typed context (EV-21, EV-22): the proto Context's wire names, nothing the edge would reject.
  Map<String, Object?> _context(String eventName, int now) {
    final c = <String, Object?>{if (locale != null) 'locale': locale, ..._hostContext(host)};
    if (_network != null) c['network'] = {'type': _network};
    if (eventName != 'consent.revoke') {
      // the revoke notice carries no profile data: no session, screen or campaign
      c['sessionId'] = _touchSession(now);
      final screen = {...?_metrics, if (_screen != null) 'name': _screen};
      if (screen.isNotEmpty) c['screen'] = screen;
      if (_landing != null) c['campaign'] = _landing;
    }
    return c;
  }

  String? _eventTraceparent(String? perEvent) {
    if (perEvent != null) return validTraceparent(perEvent);
    try {
      return validTraceparent(traceparent?.call());
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic> _make(String eventName, Map<String, Object?> attributes, [String? perEventTraceparent]) {
    final now = _now();
    final tp = _eventTraceparent(perEventTraceparent);
    return {
      'eventId': uuidv7(now),
      'eventName': eventName,
      'occurredAt': DateTime.fromMillisecondsSinceEpoch(now, isUtc: true).toIso8601String(),
      'subject': {'propertyIdScoped': _anon, if (_accountId != null) 'accountId': _accountId},
      // the edge rejects events without a purpose; events only leave after analytics consent
      'purposes': ['PURPOSE_ANALYTICS'],
      // context is a closed proto message on the edge: unknown keys reject the whole event
      'context': _context(eventName, now),
      'attributes': _groupId != null && eventName != 'consent.revoke' &&
              !attributes.containsKey(r'$group_id')
          ? {...attributes, r'$group_id': _groupId}
          : attributes,
      'provenance': {'sdk': 'bivrotha-flutter', 'sdkVersion': sdkVersion},
      if (tp != null) 'traceparent': tp,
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
    this.candidates,
    this.seenIds,
    this.filters,
    this.rules,
    this.limit,
    this.purpose,
    this.fields,
    this.paging,
    this.cursor,
    this.mix,
    this.sponsored,
    this.vector,
  });

  final String? slot, catalog, strategy, itemId, segmentId, purpose;
  final List<String>? candidateIds, seenIds, fields;

  /// Re-rank with attributes: id, brand, size, category, price (number or {amount, currency}), ...
  final List<Map<String, Object?>>? candidates;

  /// Sent as-is: see docs/recommendations.md section 6.
  final Map<String, Object?>? filters, rules;
  final int? limit;

  /// `true` stores the whole ranked list (up to 1000 items) for 30 minutes after its last read and
  /// answers `nextCursor` (RC-50); send it as [cursor] for the next page, or use [Bivrotha.recommendationPages].
  /// Not with [candidateIds], [candidates] or a [mix].
  final bool? paging;

  /// The `nextCursor` of an earlier paged answer: the next [limit] items of the same list. Only [limit]
  /// and [fields] may accompany it; an expired list answers 410 `cursor_expired`.
  final String? cursor;

  /// Blend 2 to 5 strategies into one list (RC-58), interleaved by `share`. Not with [strategy],
  /// [candidateIds] or [candidates]. The answer's strategy is `mix`.
  final List<RecommendMixEntry>? mix;

  /// Paid candidates placed at fixed positions among the organic items (RC-69): `{candidates: [{id, bid}], positions, minRelevance, max}`. Placed items answer `sponsored: true` and reason `sponsored`; always show the Sponsored label.
  final Map<String, Object?>? sponsored;

  /// RC-62, `visually_similar`: rank against this instead of the anchor's stored vector: `{space?, values?, text?}`: `values` (exactly the space's dimension) or `text` (a computed space).
  final Map<String, Object?>? vector;

  /// This request with [paging] set and [cursor] replaced ('' clears it).
  RecommendRequest copyWith({bool? paging, String? cursor}) => RecommendRequest(
        slot: slot,
        catalog: catalog,
        strategy: strategy,
        itemId: itemId,
        segmentId: segmentId,
        candidateIds: candidateIds,
        candidates: candidates,
        seenIds: seenIds,
        filters: filters,
        rules: rules,
        limit: limit,
        purpose: purpose,
        fields: fields,
        paging: paging ?? this.paging,
        cursor: cursor == null ? this.cursor : (cursor.isEmpty ? null : cursor),
        mix: mix,
        sponsored: sponsored,
        vector: vector,
      );

  Map<String, Object?> toJson({String? subject}) => {
        if (subject != null) 'subject': subject,
        if (slot != null) 'slot': slot,
        if (catalog != null) 'catalog': catalog,
        if (strategy != null) 'strategy': strategy,
        if (itemId != null) 'itemId': itemId,
        if (segmentId != null) 'segmentId': segmentId,
        if (candidateIds != null) 'candidateIds': candidateIds,
        if (candidates != null) 'candidates': candidates,
        if (seenIds != null) 'seenIds': seenIds,
        if (filters != null) 'filters': filters,
        if (rules != null) 'rules': rules,
        if (limit != null) 'limit': limit,
        if (purpose != null) 'purpose': purpose,
        if (fields != null) 'fields': fields,
        if (paging != null) 'paging': paging,
        if (cursor != null) 'cursor': cursor,
        if (mix != null) 'mix': [for (final m in mix!) m.toJson()],
        if (sponsored != null) 'sponsored': sponsored,
        if (vector != null) 'vector': vector,
      };
}

/// One component of a [RecommendRequest.mix]: the shares are relative and normalised to sum to 1.
class RecommendMixEntry {
  const RecommendMixEntry(this.strategy, this.share, {this.itemId, this.itemIds, this.segmentId});

  final String strategy;

  /// Greater than 0.
  final double share;

  /// Anchor item of this component alone.
  final String? itemId;

  /// Anchor items of this component alone (at most 50).
  final List<String>? itemIds;

  /// Segment of this component alone (popular_in_segment).
  final String? segmentId;

  Map<String, Object?> toJson() => {
        'strategy': strategy,
        'share': share,
        if (itemId != null) 'itemId': itemId,
        if (itemIds != null) 'itemIds': itemIds,
        if (segmentId != null) 'segmentId': segmentId,
      };
}

class RecItem {
  const RecItem(this.id, this.score,
      {this.reasonCode, this.reasonText, this.reasonOwner, this.strategy, this.fields = const {}});

  final String id;
  final double score;
  /// [reasonOwner] is the followed owner behind a `followed_owner` reason.
  final String? reasonCode, reasonText, reasonOwner;

  /// Blended answers (RC-58): the component (strategy) that supplied this item.
  final String? strategy;

  /// Catalog fields as returned (title, url, image, price, currency, ...).
  final Map<String, Object?> fields;

  factory RecItem.fromJson(Map<String, dynamic> j) {
    final reason = j['reason'] as Map<String, dynamic>?;
    return RecItem(
      (j['id'] ?? j['itemId']) as String,
      (j['score'] as num? ?? 0).toDouble(), // protojson omits zero doubles
      reasonCode: reason?['code'] as String?,
      reasonText: reason?['text'] as String?,
      reasonOwner: reason?['owner'] as String?,
      strategy: j['strategy'] as String?,
      fields: {
        for (final e in j.entries)
          if (!const {'id', 'itemId', 'score', 'reason', 'strategy'}.contains(e.key)) e.key: e.value,
      },
    );
  }
}

/// The recommend response. Send [recId] with recommendation_shown / clicked / converted.
class Recommendations {
  const Recommendations(
      {this.recId,
      this.strategy,
      this.variant,
      this.fallback,
      this.personalized,
      required this.items,
      this.removed = const [],
      this.nextCursor,
      this.mix});

  final String? recId, strategy, variant, fallback;

  /// False when the list was built without the person's profile (no consent, or no signal).
  final bool? personalized;
  final List<RecItem> items;

  /// Re-rank mode: candidates you sent that were left out, as {id, reason}.
  final List<({String id, String reason})> removed;

  /// Paged answers (RC-50): the cursor of the next page (send it as `cursor`); null on the last page.
  final String? nextCursor;

  /// Blended answers (RC-58): how many items each component served.
  final List<RecommendMixServed>? mix;

  factory Recommendations.fromJson(Map<String, dynamic> j) => Recommendations(
        recId: j['recId'] as String?,
        strategy: j['strategy'] as String?,
        variant: j['variant'] as String?,
        fallback: j['fallback'] as String?,
        personalized: j['personalized'] as bool?,
        items: [
          for (final i in (j['items'] as List? ?? const []).cast<Map<String, dynamic>>())
            if (i['id'] != null || i['itemId'] != null) RecItem.fromJson(i),
        ],
        removed: [
          for (final r in (j['removed'] as List? ?? const []).cast<Map<String, dynamic>>())
            (id: r['id'] as String, reason: r['reason'] as String? ?? ''),
        ],
        nextCursor: j['nextCursor'] as String?,
        mix: j['mix'] == null
            ? null
            : [
                for (final c in (j['mix'] as List).cast<Map<String, dynamic>>())
                  RecommendMixServed(c['strategy'] as String, (c['share'] as num? ?? 0).toDouble(),
                      (c['served'] as num? ?? 0).toInt(),
                      fallback: c['fallback'] as String?),
              ],
      );
}

/// What one component of a blended answer served.
class RecommendMixServed {
  const RecommendMixServed(this.strategy, this.share, this.served, {this.fallback});

  final String strategy;
  final double share;
  final int served;

  /// Why it served nothing: `no_subject`, `no_consent`, `cold_start`, `unknown_item` ...
  final String? fallback;
}
