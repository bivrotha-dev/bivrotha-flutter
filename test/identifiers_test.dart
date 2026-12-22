import 'dart:convert';
import 'dart:io';

import 'package:bivrotha/bivrotha_core.dart';
import 'package:test/test.dart';

// The identifierHelpers section of sdk/conformance.json (testdata/ in the mirror).
void main() {
  final file = File('testdata/conformance.json').existsSync()
      ? File('testdata/conformance.json')
      : File('../conformance.json');
  final cases = (jsonDecode(file.readAsStringSync())['identifierHelpers']['cases'] as List).cast<Map<String, dynamic>>();
  for (final c in cases) {
    test(c['name'] as String, () {
      final code = c['defaultCallingCode'] as String?;
      final Object? got = switch (c['fn']) {
        'normalizeEmail' => normalizeEmail(c['input'] as String),
        'normalizePhone' => normalizePhone(c['input'] as String, code),
        'hashIdentifier' => hashIdentifier(c['kind'] as String, c['input'] as String, code),
        _ => scrubPii(c['input'], allow: ((c['allow'] ?? []) as List).cast<String>(), deny: ((c['deny'] ?? []) as List).cast<String>()),
      };
      expect(got, c['expect']);
    });
  }
  test('sha256 of the empty string and of a long input', () {
    expect(sha256Hex(<int>[]), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
    expect(sha256Hex(utf8.encode('a' * 1000)), '41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3');
  });
}
