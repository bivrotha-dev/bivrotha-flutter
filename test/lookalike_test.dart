import 'dart:convert';
import 'dart:io';

import 'package:bivrotha/bivrotha_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

// The lookalike section of sdk/conformance.json (testdata/ in the mirror).
void main() {
  final file = File('testdata/conformance.json').existsSync()
      ? File('testdata/conformance.json')
      : File('../conformance.json');
  final cases = (jsonDecode(file.readAsStringSync())['lookalike']['cases'] as List).cast<Map<String, dynamic>>();
  for (final c in cases) {
    test('lookalike: ${c['name']}', () async {
      final seen = <Object?>[];
      final client = MockClient((req) async {
        seen.add({'method': req.method, 'path': req.url.path, 'body': jsonDecode(req.body)});
        return http.Response(jsonEncode(c['response']), 200);
      });
      final bv = Bivrotha(propertyKey: 'pk', storage: MemoryStorage(), endpoint: 'https://e', client: client);
      final call = c['call'] as Map<String, dynamic>;
      final opts = (call['options'] as Map<String, dynamic>?) ?? const {};
      Future<Map<String, dynamic>> run() => call['op'] == 'lookalike'
          ? bv.lookalike(call['context'] as Map<String, dynamic>?, opts)
          : bv.lookalikeScore(call['seed'] as String, opts);
      if (c['error'] == true) {
        expect(run, throwsArgumentError);
        expect(seen, isEmpty);
        return;
      }
      expect(await run(), c['result']);
      expect(seen, [c['request']]);
    });
  }
}
