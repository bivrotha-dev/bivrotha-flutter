import 'dart:convert';

/// Identifier helpers (shared vectors: sdk/conformance.d/dx-sdk-helpers.json, run by every SDK).

/// Trimmed, lower-cased address; for gmail.com and googlemail.com also without dots and `+tag`. null when it is not an address.
String? normalizeEmail(String raw) {
  final s = raw.trim().toLowerCase();
  final at = s.indexOf('@');
  if (at < 1 || at != s.lastIndexOf('@') || RegExp(r'\s').hasMatch(s)) return null;
  var local = s.substring(0, at);
  var domain = s.substring(at + 1);
  if (!domain.contains('.') || domain.startsWith('.') || domain.endsWith('.')) return null;
  if (domain == 'gmail.com' || domain == 'googlemail.com') {
    local = local.split('+').first.replaceAll('.', '');
    domain = 'gmail.com';
    if (local.isEmpty) return null;
  }
  return '$local@$domain';
}

/// E.164 (`+14155552671`) or null. A number without `+` or `00` needs [defaultCallingCode] (digits, e.g. "44");
/// its one leading 0 is dropped, except for code 1.
String? normalizePhone(String raw, [String? defaultCallingCode]) {
  final s = raw.trim();
  if (!RegExp(r'^\+?[0-9\s().-]*$').hasMatch(s)) return null;
  var digits = s.replaceAll(RegExp(r'[^0-9]'), '');
  if (s.startsWith('+')) {
    // the digits are the full number
  } else if (digits.startsWith('00')) {
    digits = digits.substring(2);
  } else if (defaultCallingCode != null && RegExp(r'^[0-9]{1,3}$').hasMatch(defaultCallingCode)) {
    digits = defaultCallingCode + (defaultCallingCode == '1' || !digits.startsWith('0') ? digits : digits.substring(1));
  } else {
    return null;
  }
  return RegExp(r'^[1-9][0-9]{7,14}$').hasMatch(digits) ? '+$digits' : null;
}

/// SHA-256 (lower-case hex) of the normalized email or phone (`kind` is "email" or "phone"), the form ad
/// platforms match on; null when it does not normalize.
String? hashIdentifier(String kind, String raw, [String? defaultCallingCode]) {
  if (kind != 'email' && kind != 'phone') throw ArgumentError('kind is email or phone');
  final v = kind == 'email' ? normalizeEmail(raw) : normalizePhone(raw, defaultCallingCode);
  return v == null ? null : sha256Hex(utf8.encode(v));
}

const _k = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

/// Plain SHA-256 (no crypto dependency), as lower-case hex.
String sha256Hex(List<int> data) {
  const m = 0xffffffff;
  int rr(int x, int n) => ((x >> n) | (x << (32 - n))) & m;
  final bytes = [...data, 0x80];
  while (bytes.length % 64 != 56) {
    bytes.add(0);
  }
  final bits = data.length * 8;
  for (var i = 7; i >= 0; i--) {
    bytes.add((bits >> (i * 8)) & 0xff);
  }
  final h = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19];
  for (var o = 0; o < bytes.length; o += 64) {
    final w = List<int>.filled(64, 0);
    for (var i = 0; i < 16; i++) {
      w[i] = (bytes[o + 4 * i] << 24) | (bytes[o + 4 * i + 1] << 16) | (bytes[o + 4 * i + 2] << 8) | bytes[o + 4 * i + 3];
    }
    for (var i = 16; i < 64; i++) {
      final s0 = rr(w[i - 15], 7) ^ rr(w[i - 15], 18) ^ (w[i - 15] >> 3);
      final s1 = rr(w[i - 2], 17) ^ rr(w[i - 2], 19) ^ (w[i - 2] >> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & m;
    }
    var [a, b, c, d, e, f, g, hh] = h;
    for (var i = 0; i < 64; i++) {
      final t1 = (hh + (rr(e, 6) ^ rr(e, 11) ^ rr(e, 25)) + ((e & f) ^ (~e & m & g)) + _k[i] + w[i]) & m;
      final t2 = ((rr(a, 2) ^ rr(a, 13) ^ rr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c))) & m;
      hh = g;
      g = f;
      f = e;
      e = (d + t1) & m;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & m;
    }
    final v = [a, b, c, d, e, f, g, hh];
    for (var i = 0; i < 8; i++) {
      h[i] = (h[i] + v[i]) & m;
    }
  }
  return h.map((x) => x.toRadixString(16).padLeft(8, '0')).join();
}

// A key is secret by its whole segments (camelCase, _, -, .), never by a substring: max_tokens, token_count,
// tokenizer and passwordless_enabled are not.
const _words = {'password', 'passwd', 'pwd', 'passphrase', 'secret', 'ssn', 'cvv', 'cvc', 'authorization'};
const _joined = {
  'apikey', 'accesskey', 'privatekey', 'secretkey', 'cardnumber', 'cardnum', 'accesstoken', 'refreshtoken', 'idtoken',
  'authtoken', 'apitoken', 'bearertoken', 'sessiontoken', 'csrftoken',
};
final _emailInText = RegExp(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}');

bool _secretKey(String key) {
  final seg = key
      .replaceAllMapped(RegExp(r'([a-z0-9])([A-Z])'), (m) => '${m[1]} ${m[2]}')
      .split(RegExp(r'[^A-Za-z0-9]+'))
      .where((x) => x.isNotEmpty)
      .map((x) => x.toLowerCase())
      .toList();
  if (seg.length == 1 && seg[0] == 'token') return true;
  for (var i = 0; i < seg.length; i++) {
    if (_words.contains(seg[i]) || _joined.contains(seg[i]) || (i > 0 && _joined.contains(seg[i - 1] + seg[i]))) return true;
  }
  return false;
}

/// A copy (maps, lists and strings) with secret keys set to "[redacted]" and email addresses in text to "[email]".
/// [allow] and [deny] are key names (any case, exact) that are never or always redacted; deny wins.
Object? scrubPii(Object? value, {List<String> allow = const [], List<String> deny = const []}) {
  final a = allow.map((k) => k.toLowerCase()).toSet();
  final d = deny.map((k) => k.toLowerCase()).toSet();
  Object? walk(Object? v) {
    if (v is String) return v.replaceAll(_emailInText, '[email]');
    if (v is List) return [for (final x in v) walk(x)];
    if (v is Map) {
      return {
        for (final e in v.entries)
          e.key: () {
            final l = e.key.toString().toLowerCase();
            return d.contains(l) || (!a.contains(l) && _secretKey(e.key.toString())) ? '[redacted]' : walk(e.value);
          }(),
      };
    }
    return v;
  }

  return walk(value);
}
